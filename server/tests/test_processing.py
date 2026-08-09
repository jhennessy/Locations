"""Tests for the stateful visit detection algorithm."""

import datetime
import threading
from unittest.mock import patch

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from database import Base
from processing import (
    haversine_m,
    snap_to_place,
    absorb_nearby_places,
    process_device_locations,
    reprocess_all,
    _run_state_machine,
    VISIT_RADIUS_M,
    LIFECYCLE_RADIUS_M,
    MIN_VISIT_DURATION_S,
    MAX_HORIZONTAL_ACCURACY_M,
)
from auth import hash_password
from models import DeviceState, Device, Location, Place, User, Visit
from tests.gps_test_fixtures import (
    GPS_TRACE,
    HOME_CENTER,
    COFFEE_SHOP_CENTER,
    OFFICE_CENTER,
)


# =====================================================================
# Haversine tests
# =====================================================================

class TestHaversine:
    def test_same_point_is_zero(self):
        assert haversine_m(37.7749, -122.4194, 37.7749, -122.4194) == 0.0

    def test_known_distance(self):
        d = haversine_m(37.7793, -122.4193, 37.7956, -122.3935)
        assert 2000 < d < 3000

    def test_short_distance(self):
        d = haversine_m(37.7749, -122.4194, 37.7758, -122.4194)
        assert 90 < d < 110


# =====================================================================
# Place snapping tests
# =====================================================================

class TestPlaceSnapping:
    def test_creates_new_place(self, db, test_user):
        place = snap_to_place(db, test_user.id, 37.7615, -122.4240)
        assert place.id is not None
        assert place.user_id == test_user.id

    def test_snaps_to_existing_place(self, db, test_user):
        place1 = snap_to_place(db, test_user.id, 37.7615, -122.4240)
        db.commit()
        place2 = snap_to_place(db, test_user.id, 37.7616, -122.4241)
        assert place2.id == place1.id

    def test_does_not_snap_to_distant_place(self, db, test_user):
        place1 = snap_to_place(db, test_user.id, 37.7615, -122.4240)
        db.commit()
        place2 = snap_to_place(db, test_user.id, 37.7738, -122.4128)
        assert place2.id != place1.id


# =====================================================================
# State machine tests
# =====================================================================

_BASE = datetime.datetime(2024, 1, 15, 8, 0, 0)


def _make_location(lat, lon, ts, device_id=1, notes=None, accuracy=10.0):
    """Helper to create a Location object for testing."""
    loc = Location(
        device_id=device_id,
        latitude=lat,
        longitude=lon,
        altitude=0,
        horizontal_accuracy=accuracy,
        speed=0.0,
        timestamp=ts,
        notes=notes,
    )
    return loc


def _t(minutes, seconds=0):
    return _BASE + datetime.timedelta(minutes=minutes, seconds=seconds)


class TestStateMachine:
    """Tests for the core state machine logic."""

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_detects_simple_visit(self, mock_geocode, db, test_user, test_device):
        """Points at same location for > 5 min should create a visit."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(3), test_device.id),
            _make_location(37.7616, -122.4240, _t(6), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        assert visits[0].is_open is True
        assert state.state == "stationary"

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_departure_finalizes_visit(self, mock_geocode, db, test_user, test_device):
        """Moving far away should finalize the open visit."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(3), test_device.id),
            _make_location(37.7616, -122.4240, _t(6), test_device.id),
            # Depart — far away
            _make_location(37.7700, -122.4100, _t(8), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        assert visits[0].is_open is False
        assert state.state == "moving"

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_lifecycle_points_extend_visit(self, mock_geocode, db, test_user, test_device):
        """Lifecycle events near anchor should extend visit duration."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(3), test_device.id),
            _make_location(37.7616, -122.4240, _t(6), test_device.id),
            # Lifecycle events during sleep — slightly offset position
            _make_location(37.7617, -122.4238, _t(30), test_device.id, notes="Geofence exit (bg: true)"),
            _make_location(37.7614, -122.4242, _t(60), test_device.id, notes="Geofence exit (bg: true)"),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        # Visit should extend to 60 minutes (the last lifecycle point)
        assert visits[0].duration_seconds >= 3500

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_lifecycle_far_away_ends_visit(self, mock_geocode, db, test_user, test_device):
        """Lifecycle event far from anchor should finalize the visit."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(3), test_device.id),
            _make_location(37.7616, -122.4240, _t(6), test_device.id),
            # Lifecycle point very far away (user left)
            _make_location(37.7800, -122.4000, _t(30), test_device.id, notes="Geofence exit (bg: true)"),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        assert visits[0].is_open is False

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_short_stay_not_detected(self, mock_geocode, db, test_user, test_device):
        """Stay shorter than min_visit_duration_s should not create a visit."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(2), test_device.id),
            _make_location(37.7616, -122.4240, _t(4), test_device.id),
            # Leave after 4 min (below 5 min threshold)
            _make_location(37.7700, -122.4100, _t(5), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 0

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_bad_accuracy_points_skipped(self, mock_geocode, db, test_user, test_device):
        """Real GPS points with bad accuracy should be filtered out."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(3), test_device.id),
            # Bad accuracy point far away — should be skipped
            _make_location(37.7800, -122.4000, _t(4), test_device.id, accuracy=500.0),
            _make_location(37.7616, -122.4240, _t(6), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        assert state.state == "stationary"

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_overnight_sparse_data(self, mock_geocode, db, test_user, test_device):
        """Overnight stay with sparse geofence data should be detected as one visit."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        evening = datetime.datetime(2024, 1, 15, 22, 0, 0)
        morning = datetime.datetime(2024, 1, 16, 7, 0, 0)

        locs = [
            # Arrive home evening
            _make_location(47.3823, 8.4966, evening, test_device.id),
            _make_location(47.3824, 8.4967, evening + datetime.timedelta(minutes=2), test_device.id),
            _make_location(47.3823, 8.4965, evening + datetime.timedelta(minutes=5), test_device.id),
            # Sparse geofence events overnight
            _make_location(47.3825, 8.4968, evening + datetime.timedelta(hours=2), test_device.id, notes="Geofence exit"),
            _make_location(47.3822, 8.4964, evening + datetime.timedelta(hours=5), test_device.id, notes="Geofence exit"),
            # Wake up and leave
            _make_location(47.3823, 8.4966, morning, test_device.id),
            _make_location(47.3700, 8.5100, morning + datetime.timedelta(minutes=5), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        assert visits[0].is_open is False
        # Should span from 22:00 to ~07:00 (9 hours)
        assert visits[0].duration_seconds >= 32000  # at least 8.9 hours

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_total_silence_overnight_is_credited(self, mock_geocode, db, test_user, test_device):
        """A night with NO points at all must still count as time at the place.

        This is the real production pattern: iOS sleeps in SLC mode and emits
        nothing until the user physically exits the geofence in the morning.
        The old code froze departure at the last evening point and discarded
        the whole night.
        """
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        evening = datetime.datetime(2024, 1, 15, 21, 30, 0)
        locs = [
            _make_location(47.3823, 8.4966, evening, test_device.id),
            _make_location(47.3824, 8.4967, evening + datetime.timedelta(minutes=3), test_device.id),
            _make_location(47.3823, 8.4965, evening + datetime.timedelta(minutes=8), test_device.id),
            # --- 8.5 hours of complete silence (phone asleep) ---
            # Wake burst: first point is already outside the visit radius,
            # which is how the geofence exit manifests.
            _make_location(47.3835, 8.4980, datetime.datetime(2024, 1, 16, 6, 5, 0), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300,
                      "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        v = visits[0]
        assert v.is_open is False
        # Departure should be bridged to the wake point (06:05), not frozen at 21:38.
        assert v.departure == datetime.datetime(2024, 1, 16, 6, 5, 0)
        assert v.duration_seconds >= 8 * 3600, "the night was discarded"

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_dwell_promoted_when_phone_slept_before_min_duration(
        self, mock_geocode, db, test_user, test_device
    ):
        """Arrive, sleep almost immediately, wake far away — still a visit.

        The phone can reach a place and go quiet before it has logged
        min_visit_duration_s worth of confirming points.  The cluster used to be
        discarded outright, losing the whole stay (~1300h across production
        data).  The silence itself is the evidence of dwell.
        """
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        arrive = datetime.datetime(2024, 1, 15, 23, 0, 0)
        locs = [
            # Only ~90s of points before the phone sleeps — under min_duration.
            _make_location(47.3823, 8.4966, arrive, test_device.id),
            _make_location(47.3824, 8.4967, arrive + datetime.timedelta(seconds=90), test_device.id),
            # --- 7h silence ---
            # Wakes up already away from the cluster.
            _make_location(47.3900, 8.5100, arrive + datetime.timedelta(hours=7), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300,
                      "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0,
                      "max_silence_bridge_s": 86400}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1, "the overnight dwell was discarded"
        assert visits[0].is_open is False
        assert visits[0].duration_seconds >= 6 * 3600

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_brief_stop_while_moving_is_not_a_visit(self, mock_geocode, db, test_user, test_device):
        """A short pause with continuous GPS must not become a visit.

        Guards the dwell-promotion path: it should fire on silence, not on
        ordinary traffic-light stops where points keep arriving.
        """
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        start = datetime.datetime(2024, 1, 15, 12, 0, 0)
        locs = [
            _make_location(47.3823, 8.4966, start + datetime.timedelta(seconds=s), test_device.id)
            for s in (0, 30, 60, 90, 120)
        ]
        # Drives off, still reporting continuously.
        locs.append(_make_location(47.3900, 8.5100, start + datetime.timedelta(seconds=170), test_device.id))
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300,
                      "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0,
                      "max_silence_bridge_s": 86400}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert visits == []

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_silence_beyond_cap_is_not_credited(self, mock_geocode, db, test_user, test_device):
        """A multi-day silence (flight, phone off) must NOT become a giant visit."""
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        start = datetime.datetime(2024, 1, 15, 10, 0, 0)
        locs = [
            _make_location(47.3823, 8.4966, start, test_device.id),
            _make_location(47.3824, 8.4967, start + datetime.timedelta(minutes=3), test_device.id),
            _make_location(47.3823, 8.4965, start + datetime.timedelta(minutes=8), test_device.id),
            # Reappears 3 days later on another continent.
            _make_location(40.7128, -74.0060, start + datetime.timedelta(days=3), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300,
                      "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0,
                      "max_silence_bridge_s": 50400}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1
        # Departure stays at the last confirmed point; we do not invent 3 days.
        assert visits[0].duration_seconds < 3600

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_place_total_duration_matches_visits(self, mock_geocode, db, test_user, test_device):
        """place.total_duration_seconds must equal the sum of its visits.

        It used to be credited once at promotion, so it missed everything the
        visit accumulated afterwards.
        """
        state = DeviceState(device_id=test_device.id, state="unknown")
        db.add(state)
        db.flush()

        start = datetime.datetime(2024, 1, 15, 9, 0, 0)
        locs = [_make_location(47.3823, 8.4966, start + datetime.timedelta(minutes=m), test_device.id)
                for m in (0, 3, 6, 10, 20, 40, 90, 150)]
        # Then leave.
        locs.append(_make_location(47.3700, 8.5100, start + datetime.timedelta(minutes=160), test_device.id))
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300,
                      "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )
        db.flush()

        assert len(visits) == 1
        place = db.query(Place).filter(Place.id == visits[0].place_id).first()
        summed = sum(v.duration_seconds for v in db.query(Visit).filter(Visit.place_id == place.id))
        assert place.total_duration_seconds == summed
        assert place.total_duration_seconds >= 150 * 60

    def test_absorb_moves_visits_and_does_not_delete_them(self, db, test_user, test_device):
        """Absorbing must repoint visits, never cascade-delete them.

        Place.visits cascades with delete-orphan, so deleting a place before its
        visits are repointed would silently destroy them.
        """
        manual = Place(
            user_id=test_user.id, latitude=47.3823, longitude=8.4966,
            name="Blue Bottle", address="Anemonenstrasse 40g",
            visit_count=0, total_duration_seconds=0, is_manual=True,
        )
        near = Place(
            user_id=test_user.id, latitude=47.38290, longitude=8.4966,
            visit_count=2, total_duration_seconds=1200, is_manual=False,
        )
        far = Place(
            user_id=test_user.id, latitude=47.3900, longitude=8.5100,
            visit_count=1, total_duration_seconds=600, is_manual=False,
        )
        db.add_all([manual, near, far])
        db.flush()

        base = datetime.datetime(2024, 1, 15, 9, 0, 0)
        near_visits = [
            Visit(device_id=test_device.id, place_id=near.id,
                  latitude=near.latitude, longitude=near.longitude,
                  arrival=base, departure=base + datetime.timedelta(minutes=10),
                  duration_seconds=600, is_open=False),
            Visit(device_id=test_device.id, place_id=near.id,
                  latitude=near.latitude, longitude=near.longitude,
                  arrival=base + datetime.timedelta(hours=2),
                  departure=base + datetime.timedelta(hours=2, minutes=10),
                  duration_seconds=600, is_open=False),
        ]
        far_visit = Visit(
            device_id=test_device.id, place_id=far.id,
            latitude=far.latitude, longitude=far.longitude,
            arrival=base + datetime.timedelta(hours=5),
            departure=base + datetime.timedelta(hours=5, minutes=10),
            duration_seconds=600, is_open=False,
        )
        db.add_all(near_visits + [far_visit])
        db.flush()
        total_before = db.query(Visit).count()

        result = absorb_nearby_places(
            db, manual, {"place_snap_radius_m": 80.0, "manual_snap_multiplier": 2.0}
        )
        db.flush()

        assert result["absorbed"] == 1
        assert result["visits_moved"] == 2
        # Nothing was destroyed.
        assert db.query(Visit).count() == total_before
        # The near place is gone, its visits now belong to the manual place.
        assert db.query(Place).filter(Place.id == near.id).first() is None
        assert db.query(Visit).filter(Visit.place_id == manual.id).count() == 2
        # The distant place is untouched.
        assert db.query(Place).filter(Place.id == far.id).first() is not None
        assert far_visit.place_id == far.id
        # Counters recomputed from the visits themselves.
        assert manual.visit_count == 2
        assert manual.total_duration_seconds == 1200
        # Denormalized address refreshed on the moved visits.
        assert all(v.address == "Anemonenstrasse 40g"
                   for v in db.query(Visit).filter(Visit.place_id == manual.id))

    def test_reprocess_keeps_custom_places(self, db, test_user, test_device):
        """A regenerate must not discard the user's corrections."""
        custom = Place(
            user_id=test_user.id, latitude=47.3823, longitude=8.4966,
            name="Home", address="Anemonenstrasse 40g",
            visit_count=9, total_duration_seconds=99999, is_manual=True,
        )
        auto = Place(
            user_id=test_user.id, latitude=47.4000, longitude=8.6000,
            visit_count=3, total_duration_seconds=1800, is_manual=False,
        )
        db.add_all([custom, auto])
        db.flush()
        custom_id, auto_id = custom.id, auto.id

        with patch("processing.reverse_geocode", return_value=None):
            result = reprocess_all(db, test_user.id)
        # The deletes were bulk (synchronize_session=False), so drop anything
        # still cached in the identity map before asserting.
        db.expire_all()

        survivor = db.query(Place).filter(Place.id == custom_id).first()
        assert survivor is not None, "the custom place was destroyed"
        assert survivor.name == "Home"
        assert survivor.address == "Anemonenstrasse 40g"
        assert survivor.latitude == 47.3823
        assert survivor.is_manual is True
        assert result["places_kept"] == 1
        # The auto place is gone; it gets rebuilt from raw data if warranted.
        assert db.query(Place).filter(Place.id == auto_id).first() is None

    def test_absorb_ignores_other_manual_places(self, db, test_user):
        """One custom place must not swallow another."""
        a = Place(user_id=test_user.id, latitude=47.3823, longitude=8.4966,
                  visit_count=0, total_duration_seconds=0, is_manual=True)
        b = Place(user_id=test_user.id, latitude=47.38290, longitude=8.4966,
                  visit_count=0, total_duration_seconds=0, is_manual=True)
        db.add_all([a, b])
        db.flush()

        result = absorb_nearby_places(
            db, a, {"place_snap_radius_m": 80.0, "manual_snap_multiplier": 2.0}
        )
        assert result["absorbed"] == 0
        assert db.query(Place).filter(Place.id == b.id).first() is not None

    def test_manual_place_wins_over_closer_auto_place(self, db, test_user):
        """A custom place is ground truth: it beats a nearer auto place."""
        auto = snap_to_place(db, test_user.id, 47.3823, 8.4966, {"place_snap_radius_m": 80.0})
        auto.visit_count = 1
        manual = Place(
            user_id=test_user.id, latitude=47.38300, longitude=8.4966,
            visit_count=0, total_duration_seconds=0, is_manual=True,
        )
        db.add(manual)
        db.flush()

        # A point right on top of the auto place: the manual one is ~78m away
        # but must still win.
        chosen = snap_to_place(
            db, test_user.id, 47.3823, 8.4966,
            {"place_snap_radius_m": 80.0, "manual_snap_multiplier": 2.0},
        )
        assert chosen.id == manual.id

    def test_manual_place_centroid_never_drifts(self, db, test_user):
        """The user's chosen coordinates must not be averaged away."""
        manual = Place(
            user_id=test_user.id, latitude=47.3823, longitude=8.4966,
            visit_count=5, total_duration_seconds=0, is_manual=True,
        )
        db.add(manual)
        db.flush()
        lat, lon = manual.latitude, manual.longitude

        snap_to_place(db, test_user.id, 47.38270, 8.49700,
                      {"place_snap_radius_m": 80.0, "manual_snap_multiplier": 2.0})
        assert manual.latitude == lat
        assert manual.longitude == lon

    def test_manual_place_beyond_widened_radius_is_not_used(self, db, test_user):
        """The widened radius is still a radius, not unlimited reach."""
        manual = Place(
            user_id=test_user.id, latitude=47.3823, longitude=8.4966,
            visit_count=0, total_duration_seconds=0, is_manual=True,
        )
        db.add(manual)
        db.flush()

        # ~330m away: outside 80 * 2.
        chosen = snap_to_place(
            db, test_user.id, 47.38530, 8.4966,
            {"place_snap_radius_m": 80.0, "manual_snap_multiplier": 2.0},
        )
        assert chosen.id != manual.id
        assert chosen.is_manual in (False, None)

    def test_snap_updates_centroid_toward_new_visit(self, db, test_user):
        """Snapping nudges the stored centroid instead of freezing it forever."""
        p = snap_to_place(db, test_user.id, 47.3823, 8.4966, {"place_snap_radius_m": 75.0})
        p.visit_count = 1
        db.flush()
        original_lat = p.latitude

        # A second visit ~40m north snaps to the same place and should move it.
        again = snap_to_place(db, test_user.id, 47.38266, 8.4966, {"place_snap_radius_m": 75.0})
        assert again.id == p.id
        assert again.latitude != original_lat
        assert original_lat < again.latitude < 47.38266


# =====================================================================
# Full pipeline tests
# =====================================================================

class TestProcessDeviceLocations:
    @patch("processing.reverse_geocode", return_value="123 Test St, San Francisco, CA")
    def test_full_pipeline(self, mock_geocode, db, test_user, populated_device):
        visits = process_device_locations(db, populated_device.id, test_user.id)

        assert len(visits) == 3
        assert all(v.place_id is not None for v in visits)

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_incremental_processing(self, mock_geocode, db, test_user, populated_device):
        visits1 = process_device_locations(db, populated_device.id, test_user.id)
        assert len(visits1) == 3

        # Second run (no new data) should find nothing new
        visits2 = process_device_locations(db, populated_device.id, test_user.id)
        assert len(visits2) == 0

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_places_are_created(self, mock_geocode, db, test_user, populated_device):
        process_device_locations(db, populated_device.id, test_user.id)
        places = db.query(Place).filter(Place.user_id == test_user.id).all()
        assert len(places) == 3

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_place_visit_counts(self, mock_geocode, db, test_user, populated_device):
        process_device_locations(db, populated_device.id, test_user.id)
        places = db.query(Place).filter(Place.user_id == test_user.id).all()
        total_visits = sum(p.visit_count for p in places)
        assert total_visits == 3

    def test_empty_device(self, db, test_user, test_device):
        visits = process_device_locations(db, test_device.id, test_user.id)
        assert len(visits) == 0


# =====================================================================
# Reprocessing tests
# =====================================================================

class TestReprocessAll:
    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_reprocess_produces_visits(self, mock_geocode, db, test_user, populated_device):
        result = reprocess_all(db, test_user.id)
        assert result["visits_created"] == 3
        assert result["places_created"] == 3

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_reprocess_cleans_old_data(self, mock_geocode, db, test_user, populated_device):
        # First process
        process_device_locations(db, populated_device.id, test_user.id)
        assert db.query(Visit).count() == 3

        # Reprocess should rebuild, not duplicate
        result = reprocess_all(db, test_user.id)
        assert db.query(Visit).count() == 3

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_reprocess_closes_all_visits(self, mock_geocode, db, test_user, populated_device):
        result = reprocess_all(db, test_user.id)
        open_visits = db.query(Visit).filter(Visit.is_open == True).count()
        assert open_visits == 0


# =====================================================================
# Robustness regression tests
# =====================================================================

class TestStuckStateRecovery:
    """If a DeviceState ever ends up with state != 'stationary' but a non-None
    open_visit_id (e.g. from a historical concurrent-write race), the moving→
    stationary promote guard would refuse to fire — and the device would never
    detect another visit. The state machine must self-heal on entry.
    """

    @patch("processing.reverse_geocode", return_value="Test Address")
    def test_orphan_open_visit_id_does_not_block_promotion(
        self, mock_geocode, db, test_user, test_device
    ):
        # Create a closed visit then point a 'moving' state at it as orphan.
        place = Place(user_id=test_user.id, latitude=51.92, longitude=-8.69, address="Old")
        db.add(place)
        db.flush()
        orphan = Visit(
            device_id=test_device.id,
            place_id=place.id,
            latitude=51.92,
            longitude=-8.69,
            arrival=_t(-1000),
            departure=_t(-900),
            duration_seconds=6000,
            is_open=True,  # marked open even though state thinks we moved on
        )
        db.add(orphan)
        db.flush()

        state = DeviceState(
            device_id=test_device.id,
            state="moving",
            anchor_latitude=47.382,
            anchor_longitude=8.496,
            arrived_at=_t(0),
            last_confirmed_at=_t(0),
            open_visit_id=orphan.id,  # stale
        )
        db.add(state)
        db.flush()

        # Feed a normal stationary cluster — should still promote.
        locs = [
            _make_location(37.7615, -122.4240, _t(0), test_device.id),
            _make_location(37.7615, -122.4241, _t(3), test_device.id),
            _make_location(37.7616, -122.4240, _t(6), test_device.id),
        ]
        for loc in locs:
            db.add(loc)
        db.flush()

        thresholds = {"visit_radius_m": 50.0, "min_visit_duration_s": 300, "place_snap_radius_m": 75.0, "max_horizontal_accuracy_m": 100.0}
        visits = _run_state_machine(
            db, state, locs, test_user.id, test_device.id,
            50.0, 150.0, 300, 100.0, thresholds,
        )

        assert len(visits) == 1, "stale open_visit_id must not block new promotion"
        assert state.state == "stationary"
        # The orphan visit was closed by the recovery path.
        db.refresh(orphan)
        assert orphan.is_open is False


class TestConcurrentBatchUploads:
    """Two batches arriving for the same device within a few ms must not both
    promote the same cluster and create duplicate Place + Visit rows. This
    reproduces the production race that left identical Place 87/88 (same
    coords, same address) and an orphan-open Visit pointing at the loser.
    """

    @patch("processing.reverse_geocode", return_value="Concurrent Test")
    def test_two_simultaneous_batches_do_not_duplicate(self, mock_geocode):
        # Need a shared in-memory DB across threads — StaticPool keeps one connection.
        engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=engine)
        Session = sessionmaker(bind=engine)

        # Seed user + device
        seed = Session()
        user = User(username="u", email="u@e.com", password_hash=hash_password("p"))
        seed.add(user)
        seed.commit()
        device = Device(name="D", identifier="d", user_id=user.id)
        seed.add(device)
        seed.commit()
        user_id = user.id
        device_id = device.id

        # Seed enough points to trigger a promote (>5 min cluster at one spot)
        base = datetime.datetime(2024, 1, 15, 8, 0, 0)
        for mins in (0, 2, 4, 6, 8):
            seed.add(Location(
                device_id=device_id,
                latitude=51.92316,
                longitude=-8.69376,
                horizontal_accuracy=10.0,
                timestamp=base + datetime.timedelta(minutes=mins),
            ))
        seed.commit()
        seed.close()

        # Two threads call process_device_locations concurrently.
        results: list[int] = []
        errors: list[Exception] = []
        barrier = threading.Barrier(2)

        def worker():
            try:
                sess = Session()
                barrier.wait()  # release both threads at exactly the same time
                visits = process_device_locations(sess, device_id, user_id)
                results.append(len(visits))
                sess.close()
            except Exception as e:  # pragma: no cover - surfaced via assertion below
                errors.append(e)

        t1 = threading.Thread(target=worker)
        t2 = threading.Thread(target=worker)
        t1.start(); t2.start()
        t1.join(); t2.join()

        assert not errors, f"threads raised: {errors}"

        check = Session()
        try:
            places = check.query(Place).filter(Place.user_id == user_id).all()
            visits = check.query(Visit).filter(Visit.device_id == device_id).all()
            open_visits = [v for v in visits if v.is_open]
            assert len(places) == 1, f"expected 1 place, got {len(places)} (race regression)"
            assert len(visits) == 1, f"expected 1 visit, got {len(visits)} (race regression)"
            assert len(open_visits) <= 1
        finally:
            check.close()

import SwiftUI

/// Defers view creation until it appears on screen.
struct LazyView<Content: View>: View {
    let build: () -> Content
    init(_ build: @autoclosure @escaping () -> Content) {
        self.build = build
    }
    var body: Content { build() }
}

struct ContentView: View {
    @EnvironmentObject var api: APIService
    @ObservedObject var locationService = LocationService.shared
    @State private var isReady = false

    var body: some View {
        Group {
            if !isReady {
                VStack(spacing: 16) {
                    Image(systemName: "location.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.white, Color.accentColor)
                        .accessibilityHidden(true)
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
                .accessibilityLabel("Loading")
            } else if !api.isAuthenticated {
                LoginView()
            } else if locationService.deviceId == nil {
                DeviceSelectionView()
            } else {
                TabView {
                    TrackingView()
                        .tabItem {
                            Label("Tracking", systemImage: "location.fill")
                        }

                    LazyView(VisitsView())
                        .tabItem {
                            Label("Visits", systemImage: "mappin.and.ellipse")
                        }

                    LazyView(FrequentPlacesView())
                        .tabItem {
                            Label("Places", systemImage: "star.fill")
                        }

                    LazyView(SettingsView())
                        .tabItem {
                            Label("Settings", systemImage: "gear")
                        }
                }
            }
        }
        // Crossfade between the loading / login / device-picker / main states
        // instead of hard-cutting.
        .animation(.easeInOut(duration: 0.2), value: isReady)
        .animation(.easeInOut(duration: 0.2), value: api.isAuthenticated)
        .task {
            isReady = true
        }
    }
}

import SwiftUI

struct LoginView: View {
    @EnvironmentObject var api: APIService

    @State private var username = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showRegister = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 12) {
                        Image(systemName: "location.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white, Color.accentColor)
                            .accessibilityHidden(true)

                        Text("Locationz")
                            .font(.largeTitle.bold())

                        Text("Sign in to start tracking")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 48)

                    VStack(spacing: 12) {
                        TextField("Username", text: $username)
                            .textContentType(.username)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.next)
                            .padding(12)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .onSubmit { if canSubmit { login() } }
                            .padding(12)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        if let error = errorMessage {
                            Label(error, systemImage: "exclamationmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .transition(.opacity)
                        }

                        Button(action: login) {
                            Group {
                                if isLoading {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Text("Login")
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(!canSubmit)
                        .padding(.top, 4)
                        .accessibilityLabel(isLoading ? "Logging in" : "Login")
                    }

                    Button("Create an account") {
                        showRegister = true
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 32)
                .animation(.default, value: errorMessage)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .sheet(isPresented: $showRegister) {
                RegisterView()
            }
        }
    }

    private var canSubmit: Bool {
        !username.isEmpty && !password.isEmpty && !isLoading
    }

    private func login() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                try await api.login(username: username, password: password)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

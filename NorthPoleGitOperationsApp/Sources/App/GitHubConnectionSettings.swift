import AppKit
import SwiftUI

@MainActor
struct GitHubConnectionSettings: View {
    @State private var connection: GitHubConnection?
    @State private var deviceAuthorization: GitHubDeviceAuthorization?
    @State private var connectionTask: Task<Void, Never>?
    @State private var isConnecting = false
    @State private var message: String?
    @State private var isMessageError = false

    private let service = GitHubOAuthService()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("GitHub Device Flow", systemImage: "person.crop.circle")
                .rbwmFont(size: 13, weight: .semibold)

            if let connection {
                HStack {
                    Label(
                        connection.accountLogin.map { "Connected as @\($0)" }
                            ?? "Connected; account not identified",
                        systemImage: "checkmark.circle.fill"
                    )
                        .foregroundStyle(Color.textPrimary)
                    Spacer()
                    Button("Reconnect with updated permissions", action: connect)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isConnecting)
                    Button("Disconnect", role: .destructive, action: disconnect)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isConnecting)
                }
                if let refreshReason = connection.permissionRefreshReason {
                    Label("Reconnect required for current GitHub permissions", systemImage: "exclamationmark.lock.fill")
                        .rbwmFont(size: 11, weight: .semibold)
                        .foregroundStyle(Color.statusWarning)
                    Text(refreshReason)
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                        .textSelection(.enabled)
                }
                if connection.accountLogin == nil {
                    Button("Reconnect to identify account", action: connect)
                        .buttonStyle(.bordered)
                        .disabled(isConnecting)
                }
            } else {
                Button("Connect GitHub", action: connect)
                    .buttonStyle(.borderedProminent)
                    .disabled(isConnecting)
            }

            Text(
                "Requests repo, read:user, and workflow. The repo scope enables HTTPS Git access to repositories your account can access, including private repositories, and grants broad access to those repositories. " +
                "The workflow scope is needed to publish repositories containing GitHub Actions workflow files. " +
                "The token is stored in this Mac's Keychain and powers HTTPS Git authentication. " +
                "My Repo remains limited to public-repository browsing, creation and metadata updates. Repository deletion is not included. " +
                "Device Flow must be enabled in the GitHub OAuth App settings. Disconnect removes the local token; " +
                "revoke the OAuth grant in GitHub settings to invalidate it."
            )
            .rbwmFont(size: 13)
            .foregroundStyle(.secondary)

            if let deviceAuthorization {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Enter this code on GitHub:")
                        .rbwmFont(size: 13)
                    Text(deviceAuthorization.userCode)
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("github.deviceCode")
                    HStack {
                        Button("Open GitHub") {
                            if !NSWorkspace.shared.open(deviceAuthorization.verificationURL) {
                                message = "Could not open GitHub. Visit \(deviceAuthorization.verificationURL.absoluteString) manually."
                            }
                        }
                        Button("Cancel", role: .cancel, action: cancelConnection)
                    }
                }
                .padding(10)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if isConnecting {
                ProgressView("Waiting for GitHub authorization…")
                    .controlSize(.small)
            }
            if let message {
                Text(message)
                    .rbwmFont(size: 13)
                    .foregroundStyle(isMessageError ? Color.statusDanger : .secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rbwmAnimate(isConnecting, using: RBWMMotion.disclosure)
        .onAppear(perform: loadConnection)
    }

    private func loadConnection() {
        do {
            connection = try GitHubCredentialStore.currentConnection()
        } catch {
            message = error.localizedDescription
            isMessageError = true
        }
    }

    private func connect() {
        guard connectionTask == nil else { return }
        isConnecting = true
        message = nil
        isMessageError = false
        connectionTask = Task {
            defer {
                isConnecting = false
                connectionTask = nil
            }
            do {
                let authorization = try await service.requestDeviceAuthorization()
                deviceAuthorization = authorization
                let newConnection = try await service.authorize(authorization)
                connection = newConnection
                deviceAuthorization = nil
                message = "GitHub connection updated with repo, read:user, and workflow permissions."
                isMessageError = false
                NotificationCenter.default.post(name: .rbwmGitHubConnectionChanged, object: nil)
            } catch is CancellationError {
                deviceAuthorization = nil
            } catch {
                deviceAuthorization = nil
                message = error.localizedDescription
                isMessageError = true
            }
        }
    }

    private func cancelConnection() {
        connectionTask?.cancel()
        deviceAuthorization = nil
        isConnecting = false
    }

    private func disconnect() {
        do {
            try GitHubCredentialStore.remove()
            connection = nil
            message = "The credential was removed from this Mac. Revoke the OAuth grant in GitHub settings to invalidate it."
            isMessageError = false
            NotificationCenter.default.post(name: .rbwmGitHubConnectionChanged, object: nil)
        } catch {
            message = error.localizedDescription
            isMessageError = true
        }
    }
}

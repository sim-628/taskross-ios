@preconcurrency import GoogleSignIn
import SwiftUI

struct GoogleLoginView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var busy = false
    @State private var options = false
    @State private var notice: String?
    @ScaledMetric(relativeTo: .body) private var buttonHeight = 50.0

    var body: some View {
        VStack(spacing: 0) {
            Text("Taskross")
                .font(.maco(.title, size: 24).weight(.semibold))
                .frame(minHeight: 38)
                .padding(.top, heightClass == .compact ? 12 : 60)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let notice {
                Text(notice).font(.maco(.footnote)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.bottom, 12)
            }
            Button(action: signIn) {
                HStack(spacing: 12) {
                    if busy {
                        ProgressView().controlSize(.small).tint(.black)
                            .frame(width: 20, height: 20)
                    } else {
                        Image("GoogleMark").resizable().scaledToFit().frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                    }
                    Text("Sign in with Google").font(.maco(.subheadline, size: 14))
                }
                .foregroundStyle(Color(white: 0.12))
                .frame(maxWidth: .infinity, minHeight: buttonHeight)
                .background(.white, in: Capsule())
                .overlay { Capsule().strokeBorder(Color(red: 116.0/255, green: 119.0/255, blue: 117.0/255), lineWidth: 1) }
                .contentShape(Capsule())
            }
            .accessibilityIdentifier("login.google")
            Button("More Options") { options = true }
                .font(.maco(.body)).frame(maxWidth: .infinity, minHeight: buttonHeight)
                .padding(.top, 12).accessibilityIdentifier("login.options")
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .padding(.horizontal, 20)
        .padding(.bottom, heightClass == .compact ? 4 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .confirmationDialog("More Options", isPresented: $options, titleVisibility: .hidden) {
            Button("Continue without signing in") { store.continueLocally() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func signIn() {
        guard !busy else { return }
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                      var presenter = scene.keyWindow?.rootViewController else { throw ClientError.unavailable }
                while let next = presenter.presentedViewController { presenter = next }
                let nonce = UUID().uuidString
                let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter, hint: nil,
                                                                       additionalScopes: nil, nonce: nonce)
                defer { GIDSignIn.sharedInstance.signOut() }
                guard let token = result.user.idToken?.tokenString else { throw ClientError.invalidResponse }
                try await store.signIn(googleIDToken: token, nonce: nonce)
            } catch let error as NSError where error.domain == kGIDSignInErrorDomain &&
                error.code == GIDSignInError.canceled.rawValue {
                return
            } catch is CancellationError {
                return
            } catch {
                notice = store.message(error)
            }
        }
    }
}

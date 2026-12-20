import SwiftUI
import IPAToolKit

@MainActor
final class Session: ObservableObject {
    @Published var account: Account?
    @Published var restoring = true
    @Published var needsTwoFactor = false
    @Published var errorMessage: String?
    @Published var isBusy = false

    let client = IPAToolClient()

    func restore() async {
        defer { restoring = false }
        do { account = try await client.accountInfo() }
        catch IPAToolError.executableNotFound { errorMessage = IPAToolError.executableNotFound.errorDescription }
        catch { account = nil }   // simply not signed in yet
    }

    func login(email: String, password: String, code: String) async {
        isBusy = true; errorMessage = nil
        defer { isBusy = false }
        do {
            account = try await client.login(email: email, password: password, authCode: code)
            needsTwoFactor = false
        } catch IPAToolError.twoFactorRequired {
            needsTwoFactor = true
            errorMessage = IPAToolError.twoFactorRequired.errorDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func logout() async {
        try? await client.logout()
        account = nil
    }
}

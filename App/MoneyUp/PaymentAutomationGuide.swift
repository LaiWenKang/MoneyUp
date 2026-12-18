import SwiftUI

/// The person chooses the trigger and the minimum fields in Shortcuts.
/// MoneyUp only receives the text explicitly passed to Log with words.
struct PaymentAutomationGuide: View {
    var body: some View {
        List {
            Section {
                Text("automation.wallet_trigger")
                Text("automation.wallet_action")
                Text("automation.wallet_fallback")
            } header: {
                Label("automation.wallet", systemImage: "creditcard")
            } footer: {
                Text("automation.confirm")
            }
            Section {
                Text("automation.message_filter")
                Text("automation.message_fields")
            } header: {
                Label("automation.messages", systemImage: "envelope")
            }
            Section {
                Text("automation.receipt")
            } header: {
                Label("automation.qr", systemImage: "qrcode")
            }
            Section {
                NavigationLink("settings.reminders") { ReminderSettingsView() }
            } footer: {
                Text("automation.reminders")
            }
        }
        .navigationTitle("review.automation")
        .navigationBarTitleDisplayMode(.inline)
        .moneyUpNavigationSurface()
    }
}

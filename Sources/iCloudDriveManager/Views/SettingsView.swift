import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: DriveViewModel

    var body: some View {
        VStack(spacing: 0) {
            ActionModeBanner(isDryRun: model.isDryRun, showsSettingsLink: false)
            Form {
                Section {
                    Toggle(
                        "Allow Stops",
                        isOn: Binding(
                            get: { !model.isDryRun },
                            set: { model.setDryRun(!$0) }
                        )
                    )
                    .toggleStyle(.switch)
                    Text(
                        "Allow stop requests for eligible download files in the selected folder and for eligible published batches."
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    Text("The app starts in read-only mode at every launch.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Action mode")
                }

                Section {
                    Toggle("Ask each time", isOn: $model.askEachTime)
                    Text(
                        "Confirm selected-file stops. Batch stops always ask you to confirm the entire published operation."
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                } header: {
                    Text("Stop confirmation")
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 0, maxHeight: .infinity)
        }
        .tint(BrandTheme.accent)
        .frame(width: 540, height: 400)
    }
}

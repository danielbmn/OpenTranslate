import SwiftUI

struct SettingsView: View {
    @Binding var textSizeStep: AppTextSizeStep
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .center, spacing: 12) {
                            Text("A")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)

                            Slider(
                                value: Binding(
                                    get: { Double(textSizeStep.rawValue) },
                                    set: { textSizeStep = AppTextSizeStep(rawValue: Int($0.rounded())) ?? .medium }
                                ),
                                in: 0 ... Double(AppTextSizeStep.allCases.count - 1),
                                step: 1
                            )
                            .tint(.accentColor)

                            Text("A")
                                .font(.system(size: 28, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 28)
                        }

                        Text("Sample transcript and translation text appear at this size.")
                            .font(textSizeStep.bodyFont)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Text Size")
                } footer: {
                    Text("Adjusts the size of transcribed and translated text.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

#Preview {
    SettingsView(textSizeStep: .constant(.medium))
}

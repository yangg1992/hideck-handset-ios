import SwiftUI

/// WeChat-style action sheet for picking a HiDeck line (SIM card).
/// White cells (name + subtitle), green check on the selected row, separate Cancel button.
struct LinePickerSheet: View {
    @EnvironmentObject var session: AppSession
    @Binding var selection: String
    let allowsAll: Bool
    let title: String
    @Environment(\.dismiss) private var dismiss

    init(selection: Binding<String>, allowsAll: Bool = false, title: String = "选择线路") {
        _selection = selection
        self.allowsAll = allowsAll
        self.title = title
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .padding(.top, 16)
                .padding(.bottom, 12)

            VStack(spacing: 0) {
                if allowsAll {
                    cell(name: "全部卡", subtitle: nil, value: "")
                }
                ForEach(Array(session.devices.enumerated()), id: \.offset) { _, d in
                    cell(name: displayName(d), subtitle: subtitle(d), value: AppSession.deviceId(of: d))
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 8)

            Button {
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 16))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 6)
        }
        .background(Color(.systemGroupedBackground))
        .presentationDetentsIfAvailable()
    }

    private func cell(name: String, subtitle: String?, value: String) -> some View {
        Button {
            selection = value
            dismiss()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 16))
                        .foregroundColor(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if selection == value {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(red: 0.02, green: 0.76, blue: 0.38)) // WeChat green
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 16).opacity(0.6)
        }
    }

    private func displayName(_ d: JSON) -> String {
        jsonStr(d, "name", "label", "model").nilIfEmpty ?? AppSession.deviceId(of: d)
    }

    private func subtitle(_ d: JSON) -> String {
        let carrier = jsonStr(d, "operator", "carrier", "spn").nilIfEmpty
        let iccid = jsonStr(d, "iccid").nilIfEmpty
        let id = AppSession.deviceId(of: d)
        let parts = [carrier, iccid].compactMap { $0 }
        return parts.isEmpty ? id : parts.joined(separator: " · ")
    }
}

private extension View {
    /// .presentationDetents is iOS 16+; no-op on iOS 15.
    @ViewBuilder func presentationDetentsIfAvailable() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.medium, .large])
        } else {
            self
        }
    }
}

/// Reusable "线路" trigger row/chip used by the dialer, history and SMS pages.
struct LinePickerRow: View {
    let label: String
    @Binding var selection: String
    let placeholder: String
    @Binding var isPresented: Bool

    var valueText: String {
        selection.isEmpty ? placeholder : selection
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack {
                Text(label).foregroundColor(.primary)
                Spacer()
                Text(valueText)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(.tertiaryLabel))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

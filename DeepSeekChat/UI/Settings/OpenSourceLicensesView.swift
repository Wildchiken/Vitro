import SwiftUI

/// Subpage displaying bundled KaTeX and Mermaid MIT open-source license texts.
struct OpenSourceLicensesView: View {
    var body: some View {
        Form {
            Section {
                Text(Self.loadLicense("KATEX_LICENSE", fallbackTitle: "KaTeX (MIT License)"))
                    .font(DSFont.caption.monospaced())
                    .foregroundStyle(Color.secondaryText)
                    .textSelection(.enabled)
            } header: {
                Text("KaTeX 0.16.22")
                    .font(.footnote)
                    .fontWeight(.regular)
            }

            Section {
                Text(Self.loadLicense("MERMAID_LICENSE", fallbackTitle: "Mermaid (MIT License)"))
                    .font(DSFont.caption.monospaced())
                    .foregroundStyle(Color.secondaryText)
                    .textSelection(.enabled)
            } header: {
                Text("Mermaid 11.10.1")
                    .font(.footnote)
                    .fontWeight(.regular)
            } footer: {
                Text(tr("licenseBundledNotice"))
            }
        }
        .navigationTitle(tr("openSourceLicenses"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func loadLicense(_ resource: String, fallbackTitle: String) -> String {
        let url = Bundle.main.url(forResource: resource, withExtension: "txt", subdirectory: "WebRender")
            ?? Bundle.main.url(forResource: resource, withExtension: "txt")
        if let url, let text = try? String(contentsOf: url, encoding: .utf8) {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "\(fallbackTitle)\nPermission is hereby granted, free of charge, under the MIT License."
    }
}

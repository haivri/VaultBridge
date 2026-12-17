import SwiftUI

struct PrivacyPolicyView: View {
    private static let paragraphs: [String] = {
        guard let url = Bundle.main.url(forResource: "PrivacyPolicy", withExtension: "md"),
              let policy = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return policy.components(separatedBy: "\n\n")
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if Self.paragraphs.isEmpty {
                    Text("The bundled policy could not be opened. Please contact support.")
                }
                ForEach(Self.paragraphs, id: \.self) { paragraph in
                    if paragraph.hasPrefix("#") {
                        Text(String(paragraph.drop(while: { $0 == "#" || $0 == " " })))
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(paragraph)
                    }
                }
                Link("Vault Bridge Support", destination: URL(string: "https://github.com/haivri/VaultBridge/issues")!)
            }
            .textSelection(.enabled)
            .padding()
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

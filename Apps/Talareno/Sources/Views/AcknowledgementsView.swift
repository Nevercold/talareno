// SPDX-License-Identifier: MPL-2.0

import SwiftUI

/// Licences of the third-party packages in the app. MIT requires shipping the text; add an entry with every new
/// dependency in `Packages/Core/Package.swift`.
struct AcknowledgementsView: View {
    private struct Component: Identifiable {
        let name: String
        let url: URL
        let license: String
        var id: String { name }
    }

    private static let components = [
        Component(name: "GRDB.swift", url: URL(string: "https://github.com/groue/GRDB.swift")!, license: """
            Copyright (C) 2015-2025 Gwendal Roué

            Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

            The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

            THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
            """),
    ]

    var body: some View {
        Form {
            Section {
                Text("Talareno nutzt diese Open-Source-Software. Danke an alle, die daran arbeiten!")
                    .font(.callout)
            }
            ForEach(Self.components) { component in
                Section {
                    Link(destination: component.url) { Text(verbatim: component.url.absoluteString) }
                    Text(verbatim: component.license)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } header: {
                    Text(verbatim: component.name)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Danksagungen")
    }
}

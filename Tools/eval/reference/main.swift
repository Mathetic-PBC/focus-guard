import Foundation
// Line 1: the system prompt as a JSON string. Then, for each stdin row
// "<source>\t<kind or ->\t<community or ->\t<text>", the production request body.
let settings = ClassifierSettings()
let out = FileHandle.standardOutput
out.write(Data((ClassifierRequest.quoted(ClassifierRequest.systemPrompt(settings: settings)) + "\n").utf8))
while let row = readLine(strippingNewline: true) {
    let f = row.components(separatedBy: "\t")
    guard f.count == 4, let source = ClassifierSubject.Source(rawValue: f[0]) else { continue }
    let subject = ClassifierSubject(source: source, kind: ClassifierSubject.Kind(rawValue: f[1]),
                                    text: f[3], community: f[2] == "-" ? nil : f[2])
    out.write(ClassifierRequest.body(for: subject, settings: settings))
    out.write(Data("\n".utf8))
}

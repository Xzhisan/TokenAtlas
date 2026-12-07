import SwiftUI
import AppKit
@main enum Check {
    @MainActor static func main() throws {
        let args=CommandLine.arguments
        guard args.count == 3 else {
            FileHandle.standardError.write(Data("Usage: preview input-summary.json output.png\n".utf8))
            exit(64)
        }
        let input=URL(fileURLWithPath:args[1]), output=URL(fileURLWithPath:args[2])
        guard let snap=Snapshot.read(input) else { exit(2) }
        let date=Date(timeIntervalSince1970:snap.updated)
        let v=Dashboard(snapshot:snap,now:date,selected:date,wide:true,usage:.constant(UsagePanelState()))
            .padding(18).frame(width:715,height:338).background(Ink.bg)
            .clipShape(RoundedRectangle(cornerRadius:24))
        let r=ImageRenderer(content:v);r.scale=2
        guard let image=r.cgImage, let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {exit(3)}
        try png.write(to:output)
    }
}

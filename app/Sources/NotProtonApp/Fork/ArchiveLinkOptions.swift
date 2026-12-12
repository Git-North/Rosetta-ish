// The two boxes on the Backups page for .tar.xz backups of linked prefixes: put the master folder in the same
// archive, or follow the links and store the real files. Shown only when some prefix links to a master, since
// they change nothing otherwise. Read by CompactBackup.archiveLinks. [Claude Opus 5.5, 2026-12-13]

import SwiftUI

struct ArchiveLinkOptions: View {

    let prefixes: [WinePrefix]
    @AppStorage(CompactBackup.bundleMasterKey) private var bundleMaster = false
    @AppStorage(CompactBackup.followLinksKey) private var followLinks = false

    var body: some View {
        if prefixes.contains(where: LinkedPrefix.isLinked) {
            HStack(spacing: 16) {
                Text("Archives of linked prefixes:")
                    .foregroundStyle(.secondary)
                Toggle("Include the master folder", isOn: $bundleMaster)
                    .disabled(followLinks)
                    .help("The master goes in the same .tar.xz, and the links point at it, so the archive opens anywhere.")
                Toggle("Follow links", isOn: $followLinks)
                    .help("The master's files are stored in place of the links. Git snapshots always do this.")
                Spacer()
            }
            .toggleStyle(.checkbox)
            .font(.callout)
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }
}

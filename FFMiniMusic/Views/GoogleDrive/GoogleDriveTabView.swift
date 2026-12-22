import SwiftUI

struct GoogleDriveTabView: View {
    @Environment(GoogleAuthService.self) private var googleAuth

    var body: some View {
        NavigationStack {
            Group {
                if googleAuth.isSignedIn && googleAuth.hasDriveScope {
                    DriveFolderView(folder: .root)
                } else {
                    GoogleSignInPromptView()
                        .navigationTitle("Google Drive")
                        .withMiniPlayer()
                }
            }
            .navigationDestination(for: DriveFolderCrumb.self) { crumb in
                DriveFolderView(folder: crumb)
            }
        }
    }
}

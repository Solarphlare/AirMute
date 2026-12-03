import SwiftUI

struct GeneralSettingsView: View {
    @AppStorage("client_id") private var clientId = ""
    @AppStorage("client_secret") private var clientSecret = ""
    @AppStorage("system_wide_mic_mute") private var systemWideMicMute = true
    @FocusState private var focusState: FocusedField?
    
    var body: some View {
        Form {
            Section {
                Toggle(isOn: $systemWideMicMute) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("System-wide Mic Mute")
                        Text("Muting with the headphones button mutes the microphone for every app (Discord, Google Meet, Zoom), not just Discord. When off, only Discord is muted.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            
            Section {
                TextField(text: $clientId) {
                    Text("Client ID")
                }
                .autocorrectionDisabled()
                .speechSpellsOutCharacters()
                .focused($focusState, equals: .id)
                
                TextField(text: $clientSecret) {
                    Text("Client Secret")
                }
                .autocorrectionDisabled()
                .speechSpellsOutCharacters()
                .focused($focusState, equals: .secret)
                
                VStack(alignment: .leading) {
                    if #available(macOS 15, *) {
                        HStack(spacing: 1) {
                            Text("You can obtain a Client ID and secret from the ")
                            Text("[Discord Developer Portal](https://discord.com/developers/applications).")
                                .pointerStyle(.link)
                        }
                    }
                    else {
                        Text("You can obtain a Client ID and secret from the [Discord Developer Portal](https://discord.com/developers/applications).")
                    }
                    
                    Text("Changes to the above values will require you to relaunch the app.")
                }
                .multilineTextAlignment(.leading)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            focusState = .dud
        }
    }
}

struct GeneralSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        GeneralSettingsView()
    }
}

fileprivate enum FocusedField {
    case id, secret, dud
}

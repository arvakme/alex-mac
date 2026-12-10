import AlexCore
import AppKit
import SwiftUI

struct HoverSettings: View {
    @Bindable var model: AppModel
    @State private var accessibility = SelectionReader.authorized
    @State private var screen = ScreenAccess.granted

    var body: some View {
        Form {
            Section {
                Toggle("鼠标停在单词上时显示释义", isOn: model.setting(\.hoverLookup))
                Picker("停留多久后显示", selection: model.setting(\.hoverDelay)) {
                    Text("0.4 秒").tag(0.4)
                    Text("0.7 秒").tag(0.7)
                    Text("1 秒").tag(1.0)
                    Text("1.5 秒").tag(1.5)
                }
                .disabled(!model.configuration.hoverLookup)
                if !accessibility {
                    LabeledContent("辅助功能权限") { Button("打开系统设置…", action: SelectionReader.requestPermission) }
                }
            } header: { Text("悬停查词") } footer: {
                Text("只查鼠标下的一个单词：显示音标、各个词性和常用义项，以及它在这句话里的意思。移开鼠标、点击或打字时释义消失。已经是目标语言的词不查。")
                    .foregroundStyle(TranslationPanelStyle.secondaryText)
            }
            Section {
                Toggle("读不到文字时截图识别", isOn: model.setting(\.hoverScreen))
                    .disabled(!model.configuration.hoverLookup)
                    .onChange(of: model.configuration.hoverScreen) { _, on in if on && !screen { ScreenAccess.request() } }
                LabeledContent("屏幕录制权限") {
                    if screen { Text("已授权").foregroundStyle(TranslationPanelStyle.secondaryText) }
                    else { Button("打开系统设置…", action: ScreenAccess.request) }
                }
                TextField("识图模型", text: model.setting(\.hoverModel), prompt: Text("留空则使用翻译模型"))
                    .disabled(!model.configuration.hoverScreen)
            } header: { Text("图片和无法读取的应用") } footer: {
                Text(screen || !model.configuration.hoverScreen
                     ? "图片里的字、终端等读不到文字的地方，先在本机识别鼠标附近的文字；认出单词后，才把当前窗口的截图发给你的翻译服务，由模型判断要不要显示。截图不保存。"
                     : "在系统设置里允许 Alex 录制屏幕后，需要退出并重新打开 Alex 才会生效。")
                    .foregroundStyle(TranslationPanelStyle.secondaryText)
            }
        }
        .formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibility = SelectionReader.authorized
            screen = ScreenAccess.granted
        }
    }
}

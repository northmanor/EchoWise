import SwiftUI
import AppKit
import EchoWiseCore

/// Interface language: 跟随系统 / 简体中文 / English. Stored as the app's own AppleLanguages override,
/// which macOS applies at launch, so a change asks to restart EchoWise.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "", zh = "zh-Hans", en = "en"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
    static var current: AppLanguage {
        guard let l = (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first
        else { return .system }
        return l.hasPrefix("en") ? .en : l.hasPrefix("zh") ? .zh : .system
    }
    /// The language the UI is showing right now.
    static var isEnglishUI: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true }
    func apply() {
        if self == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([rawValue], forKey: "AppleLanguages") }
    }
    static func relaunch() {
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }
}

/// 界面语言 picker (设置 → 关于, and the onboarding welcome page).
struct LanguagePicker: View {
    @State private var choice = AppLanguage.current
    @State private var askRestart = false
    var body: some View {
        Picker(selection: $choice) {
            ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
        } label: {
            Label("界面语言 / Language", systemImage: "globe")
        }
        .fixedSize()
        .onChange(of: choice) { _, new in
            guard new != AppLanguage.current else { return }
            new.apply(); askRestart = true
        }
        .alert("重新打开 EchoWise 后生效", isPresented: $askRestart) {
            Button("立即重新打开") { AppLanguage.relaunch() }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("Restart EchoWise to switch the interface language.")
        }
    }
}

/// 会议主要语言 picker (onboarding welcome page, 设置 → 转录).
struct MeetingLanguagePicker: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Picker(selection: $model.meetingLanguage) {
            ForEach(MeetingLanguage.allCases) { Text($0.label).tag($0) }
        } label: {
            Label("会议主要语言", systemImage: "waveform.badge.mic")
        }
        .help("会议里主要说的语言：每次转录前预选它，你确认后用来转录，也决定发给大模型的提示和生成纪要的语言。选「自动识别」时按本机识别的结果预选。")
    }
}

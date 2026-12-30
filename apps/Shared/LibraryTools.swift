import DesignSystem
import SwiftUI

struct LanguagePicker: View {
    @Bindable private var language = AppLanguage.shared

    var body: some View {
        Picker("Language", selection: $language.selection) {
            Text(verbatim: "简体中文").tag(AppLanguage.Choice.simplifiedChinese)
            Text(verbatim: "English").tag(AppLanguage.Choice.english)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("interface-language")
    }
}

import SwiftUI

/// Licences and sources: where the dictionary comes from and under which licence it is shared, the built-in word sets,
/// the models, the app's own code, and the full licence texts of the libraries compiled into the app. The owner agreed
/// to it before the App Store (26 December 2026; `private/docs/licenses-app-store.md`). The library texts are collected
/// from the packages by `scripts/make-licenses.py` into `licenses.json` before each build.
struct LicensesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private let packages = PackageLicense.load()

    /// The release of the public repository that holds the dictionary database under CC BY-SA 4.0.
    static let databaseRelease = "https://github.com/in4lio/dict.ki/releases/tag/dictionary-2026-12-11"

    var body: some View {
        List {
            Section(model.t("Словарь", "Dictionary")) {
                Text(model.t("Словарь собран из немецкого, английского и русского Викисловаря (выгрузки kaikki.org, сделанные Wiktextract) и частотного списка FrequencyWords. Статьи отобраны и объединены, а часть переводов и пояснений подготовили языковые модели: такие тексты помечены. Словарь распространяется под лицензией CC BY-SA 4.0, как есть, без гарантий. Условия App Store на него не распространяются.",
                             "The dictionary is built from the German, English and Russian Wiktionary (kaikki.org extracts made with Wiktextract) and the FrequencyWords frequency list. Entries are selected and combined, and some translations and notes were prepared by language models, which are marked. The dictionary is licensed under CC BY-SA 4.0, as is, without warranty. The App Store terms do not apply to it."))
                link(model.t("Лицензия CC BY-SA 4.0", "The CC BY-SA 4.0 licence"), "https://creativecommons.org/licenses/by-sa/4.0/")
                link(model.t("Викисловарь", "Wiktionary"), "https://www.wiktionary.org")
                link("kaikki.org · Wiktextract", "https://kaikki.org")
                link("FrequencyWords", "https://github.com/hermitdave/FrequencyWords")
                link(model.t("Скачать базу словаря", "Download the dictionary database"), Self.databaseRelease)
            }
            .listRowBackground(theme.surface)

            Section(model.t("Наборы слов", "Word sets")) {
                Text(model.t("Встроенные наборы A1 написаны для dict.ki и распространяются под лицензией CC BY-SA 4.0. Наборы из файла, из каталога и по ссылке — на условиях тех, кто их составил.",
                             "The built-in A1 sets were written for dict.ki and are licensed under CC BY-SA 4.0. Sets from a file, the catalog or a link come under the terms of those who made them."))
            }
            .listRowBackground(theme.surface)

            Section(model.t("Модели", "Models")) {
                Text(model.t("Открытая модель скачивается с Hugging Face, когда вы её выбираете, и действует на условиях своего издателя. Модель Apple — часть системы.",
                             "An open model is downloaded from Hugging Face when you choose it, and comes under its publisher's terms. The Apple model is part of the system."))
                link("Gemma 4 · Google · Apache 2.0", "https://huggingface.co/google/gemma-4-E4B-it")
                link("Qwen 3 · Alibaba Cloud · Apache 2.0", "https://huggingface.co/Qwen/Qwen3-4B")
                link("Qwen 3.5 · Alibaba Cloud · Apache 2.0", "https://huggingface.co/Qwen/Qwen3.5-2B")
            }
            .listRowBackground(theme.surface)

            Section(model.t("Код dict.ki", "The code of dict.ki")) {
                Text(model.t("Код приложения открыт под лицензией MIT.", "The app's code is open under the MIT licence."))
                link("github.com/in4lio/dict.ki", "https://github.com/in4lio/dict.ki")
            }
            .listRowBackground(theme.surface)

            Section {
                if packages.isEmpty {
                    Text(model.t("Тексты лицензий не собраны: scripts/make-licenses.py.", "The licence texts were not collected: scripts/make-licenses.py."))
                        .foregroundStyle(Color.red)
                }
                ForEach(packages) { package in
                    NavigationLink { LicenseTextScreen(package: package) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(package.name)
                            Text(package.version + " · " + package.kinds).font(.caption).foregroundStyle(theme.secondaryInk)
                        }
                    }
                }
            } header: {
                Text(model.t("Библиотеки", "Libraries"))
            } footer: {
                Text(model.t("Библиотеки, которые входят в приложение, с полными текстами их лицензий.",
                             "The libraries compiled into the app, with the full texts of their licences."))
                    .foregroundStyle(theme.secondaryInk)
            }
            .listRowBackground(theme.surface)
        }
        .themedList(theme)
        .navigationTitle(model.t("Лицензии и источники", "Licences and sources"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func link(_ title: String, _ address: String) -> some View {
        Link(title, destination: URL(string: address)!).tint(theme.tint)
    }
}

/// The licence and notice texts of one library, as they stand in its package, in a font that keeps their layout.
private struct LicenseTextScreen: View {
    @Environment(\.theme) private var theme
    let package: PackageLicense

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(package.texts) { text in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(text.title).font(.headline)
                        Text(text.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .themedGround(theme)
        .navigationTitle(package.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A library of the app and its licence texts, as `scripts/make-licenses.py` writes them into `licenses.json`.
struct PackageLicense: Decodable, Identifiable {
    struct LicenseText: Decodable, Identifiable {
        let title: String
        let kind: String
        let text: String
        var id: String { title }
    }

    let name: String
    let version: String
    let url: String
    let texts: [LicenseText]
    var id: String { name }

    /// The licences of its texts, each once, without the notices.
    var kinds: String {
        var seen: [String] = []
        for text in texts where text.kind != "notice" && !seen.contains(text.kind) { seen.append(text.kind) }
        return seen.joined(separator: ", ")
    }

    static func load() -> [PackageLicense] {
        struct File: Decodable { let packages: [PackageLicense] }
        guard let url = Bundle.main.url(forResource: "licenses", withExtension: "json"),
              let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.packages
    }
}

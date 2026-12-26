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
                Text(model.t("Словарь собран из немецкого, английского и русского Викисловаря (выгрузки kaikki.org, сделанные Wiktextract) и частотного списка FrequencyWords, который составил Hermit Dave. Статьи Викисловаря написали его участники. Статья словаря составлена из статей Викисловаря с тем же заголовком на одном, двух или трёх языках, например de.wiktionary.org/wiki/Arbeit. Формы и варианты написания бывают взяты и со страниц этих форм. В истории правок каждой страницы перечислены её авторы. Статьи отобраны и объединены, а часть переводов и пояснений подготовили языковые модели: такие тексты помечены. Словарь распространяется под лицензией CC BY-SA 4.0, как есть, без гарантий. Сверх неё мы ничем не ограничиваем его использование, а базу можно скачать и отдельно от приложения.",
                             "The dictionary is built from the German, English and Russian Wiktionary (kaikki.org extracts made with Wiktextract) and Hermit Dave's FrequencyWords frequency list. Wiktionary's entries were written by its contributors. Each entry of the dictionary is made from the Wiktionary entries of the same title in one, two or all three languages, such as de.wiktionary.org/wiki/Arbeit. Some forms and spellings come from the pages of those forms. The history of each page lists its authors. Entries are selected and combined, and some translations and notes were prepared by language models, which are marked. The dictionary is licensed under CC BY-SA 4.0, as is, without warranty. We impose no further restrictions on its reuse, and the database can also be downloaded apart from the app."))
                link(model.t("Лицензия CC BY-SA 4.0", "The CC BY-SA 4.0 licence"), "https://creativecommons.org/licenses/by-sa/4.0/")
                link(model.t("Викисловарь", "Wiktionary"), "https://www.wiktionary.org")
                link("kaikki.org · Wiktextract", "https://kaikki.org")
                link("FrequencyWords", "https://github.com/hermitdave/FrequencyWords")
                link(model.t("Скачать базу словаря", "Download the dictionary database"), Self.databaseRelease)
            }
            .listRowBackground(theme.surface)

            Section(model.t("Наборы слов", "Word sets")) {
                Text(model.t("Встроенные наборы A1 написаны для dict.ki и распространяются под лицензией CC BY-SA 4.0, тоже без ограничений сверх неё. Наборы из файла, из каталога и по ссылке — на условиях тех, кто их составил.",
                             "The built-in A1 sets were written for dict.ki and are licensed under CC BY-SA 4.0, with no further restrictions either. Sets from a file, the catalog or a link come under the terms of those who made them."))
            }
            .listRowBackground(theme.surface)

            Section(model.t("Модели", "Models")) {
                Text(model.t("Открытая модель скачивается с Hugging Face, когда вы её выбираете: это её версия для MLX от сообщества mlx-community. Она действует на условиях издателя модели. Модель Apple — часть системы.",
                             "An open model is downloaded from Hugging Face when you choose it, as its MLX version by the mlx-community. It comes under the terms of the model's publisher. The Apple model is part of the system."))
                link("Gemma 4 E2B · Google · Apache 2.0", "https://huggingface.co/google/gemma-4-E2B-it")
                link("Gemma 4 E4B · Google · Apache 2.0", "https://huggingface.co/google/gemma-4-E4B-it")
                link("Qwen 3 4B · Alibaba Cloud · Apache 2.0", "https://huggingface.co/Qwen/Qwen3-4B")
                link("Qwen 3.5 2B · Alibaba Cloud · Apache 2.0", "https://huggingface.co/Qwen/Qwen3.5-2B")
                link("mlx-community", "https://huggingface.co/mlx-community")
            }
            .listRowBackground(theme.surface)

            Section(model.t("Код dict.ki", "The code of dict.ki")) {
                Text(model.t("Код приложения открыт под лицензией MIT.", "The app's code is open under the MIT licence."))
                link(model.t("Исходный код на GitHub", "Source code on GitHub"), "https://github.com/in4lio/dict.ki")
            }
            .listRowBackground(theme.surface)

            Section {
                if packages.isEmpty {
                    // A build made without scripts/make-licenses.py: the archive script refuses to make one.
                    Text(model.t("В этой сборке нет текстов лицензий библиотек.", "This build lacks the licence texts of the libraries."))
                        .foregroundStyle(theme.secondaryInk)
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
                Text(model.t("Пакеты, из которых собрано приложение, с полными текстами их лицензий.",
                             "The packages the app is built from, with the full texts of their licences."))
                    .foregroundStyle(theme.secondaryInk)
            }
            .listRowBackground(theme.surface)
        }
        .themedList(theme)
        .navigationTitle(model.t("Лицензии и источники", "Licences and sources"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func link(_ title: String, _ address: String) -> some View {
        if let url = URL(string: address) { Link(title, destination: url).tint(theme.tint) }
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
        guard let url = Bundle.main.url(forResource: "licenses", withExtension: "json") else {
            print("licenses.json is not in the app: scripts/make-licenses.py")
            return []
        }
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).packages
        } catch {
            print("licenses.json does not read: \(error)")
            return []
        }
    }
}

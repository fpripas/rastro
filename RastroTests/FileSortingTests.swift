import Foundation
import Testing
@testable import Rastro

struct FileSortingTests {
    private func item(_ name: String, folder: Bool = false, package: Bool = false) -> FileItem {
        FileItem(url: URL(filePath: "/x/\(name)"), name: name, isDirectory: folder || package, isPackage: package)
    }

    @Test func foldersFirstThenNaturalOrder() {
        let items = [
            item("file10.txt"), item("file2.txt"), item("Zeta", folder: true), item("alpha", folder: true),
            item("Beta.txt"), item("App.app", package: true),
        ]
        let names = FileSorting.sorted(items).map(\.name)
        #expect(names == ["alpha", "Zeta", "App.app", "Beta.txt", "file2.txt", "file10.txt"])
    }

    @Test func unicodeAndCaseAreLocaleAware() {
        let names = FileSorting.sorted([item("éclair"), item("Eagle"), item("ezra"), item("Ångström")]).map(\.name)
        #expect(names == ["Ångström", "Eagle", "éclair", "ezra"])
    }

    @Test func caseVariantsHaveDeterministicOrder() {
        let names = FileSorting.sorted([item("readme"), item("README")]).map(\.name)
        let again = FileSorting.sorted([item("README"), item("readme")]).map(\.name)
        #expect(names == again)
    }
}

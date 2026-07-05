import Testing
@testable import MacPGP

@Suite("SidebarItem Tests")
struct SidebarItemTests {
    @Test("sidebar items stay in the intended navigation order")
    func sidebarItemsStayInNavigationOrder() {
        #expect(SidebarItem.allCases == [.keyring, .encrypt, .decrypt, .sign, .verify])
    }

    @Test("sidebar items expose stable identifiers and SF Symbols")
    func sidebarItemsExposeStableIdentifiersAndSymbols() {
        let expectedIcons: [SidebarItem: String] = [
            .keyring: "key.fill",
            .encrypt: "lock.fill",
            .decrypt: "lock.open.fill",
            .sign: "signature",
            .verify: "checkmark.seal.fill"
        ]

        for item in SidebarItem.allCases {
            #expect(item.id == item.rawValue)
            #expect(item.iconName == expectedIcons[item])
            #expect(!item.displayName.isEmpty)
            #expect(!item.description.isEmpty)
        }
    }
}

import AnahtarEntryDestination

@main
struct AnahtarEntryDestinationHarness {
    static func main() {
        expect(
            EntryDestinationPolicy.normalizedPath("Personal/Accounts", rootPath: "Personal") == "Accounts",
            "custom root names must be removed from folder paths"
        )
        expect(
            EntryDestinationPolicy.availablePaths(
                ["Personal", "Personal/Social", "Personal/Accounts"],
                rootPath: "Personal"
            ) == ["Accounts", "Social"],
            "the root must not be offered as an entry destination"
        )
        expect(
            EntryDestinationPolicy.preferredPath(
                selectedPath: "Social",
                availablePaths: ["Accounts", "Social"]
            ) == "Social",
            "the selected folder should remain the destination"
        )
        expect(
            EntryDestinationPolicy.preferredPath(
                selectedPath: nil,
                availablePaths: ["General", "General/Web"]
            ) == "General/Web",
            "new Anahtar vaults should prefer General/Web"
        )
        expect(
            EntryDestinationPolicy.preferredPath(
                selectedPath: nil,
                availablePaths: ["Accounts", "Social"]
            ) == "Accounts",
            "other vaults should use an existing folder"
        )
        expect(
            EntryDestinationPolicy.preferredPath(selectedPath: nil, availablePaths: []) == nil,
            "a vault without child folders must not show an invalid default"
        )

        print("AnahtarEntryDestinationHarness: 6 passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fatalError(message)
        }
    }
}

import AppKit

let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: state) }
let store = WardrobeStore(resource: resources, state: state)
let slots = WardrobeSlot.allCases
let items = slots.flatMap { store.items(in: $0) }
let retired = ["pine-pack", "cloud-wing"]
precondition(slots.map { store.items(in: $0).count } == [8, 7, 5], "Unexpected wardrobe counts")
precondition(Set(items.map(\.id)).count == 20 && items.allSatisfy { store.image(for: $0)?.isValid == true })
precondition(Set(store.items(in: .back).map(\.id)) == ["back-longsword", "carp-banner", "honey-uke", "daisy-bunch", "star-wand"])
for id in retired {
    let url = resources.appendingPathComponent("wardrobe/collection/\(id).png")
    precondition(!FileManager.default.fileExists(atPath: url.path))
}

struct SavedLibrary: Codable {
    var outfit: WardrobeOutfit
    var imported: [WardrobeItem]
}
let source = resources.appendingPathComponent("wardrobe/collection/berry-beret.png")
let imported = try store.importItem(from: source, slot: .head)
let adjustment = WardrobePlacement(x: 18, y: -7, scale: 1.4, angle: 30)
let kept = WardrobeOutfit(worn: [.head: imported.id, .face: "black-frames"],
                          placement: [imported.id: adjustment, "star-wand": adjustment])
let file = state.appendingPathComponent("wardrobe/library.json")
for id in retired {
    var previous = kept
    previous.worn[.back] = id
    previous.placement[id] = adjustment
    try JSONEncoder().encode(SavedLibrary(outfit: previous, imported: [imported])).write(to: file)
    let upgraded = WardrobeStore(resource: resources, state: state)
    precondition(upgraded.outfit == kept)
    precondition(upgraded.items(in: .head).last == imported && upgraded.image(for: imported)?.isValid == true)
    let saved = try JSONDecoder().decode(SavedLibrary.self, from: Data(contentsOf: file))
    precondition(saved.outfit == kept && saved.imported == [imported])
    var onlyRetired = WardrobeOutfit()
    onlyRetired.worn[.back] = id
    try upgraded.apply(onlyRetired)
    precondition(!upgraded.isWearingAccessories && upgraded.outfitBounds() == nil)
}
var complete = kept
complete.worn[.back] = "star-wand"
try store.apply(complete)
let restored = WardrobeStore(resource: resources, state: state)
precondition(restored.outfit == complete && restored.outfitBounds() != nil)
precondition(restored.rig.frameFiles.count > 100)
print("wardrobe=passed, 20 built-ins, both retired items migrated, imports and adjustments preserved")

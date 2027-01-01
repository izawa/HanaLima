import Foundation
import Testing
@testable import LimaKit

struct BoardDraftTests {
    private func draft(_ lines: [String], _ wires: [[String]] = []) -> BoardDraft { BoardDraft(BoardDefinition(gpio: .init(lines: lines, wires: wires))) }

    @Test func givesBackWhatItWasMadeFrom() throws {
        let definition = BoardDefinition(i2c: [.init(address: 0x49, celsius: -25.5), .init(address: 0x48, celsius: 25)],
                                         gpio: .init(lines: ["A", "B", "C", "D"], wires: [["A", "C"], ["B", "D"]]))
        #expect(try BoardDraft(definition).definition() == definition)
        let emptyBus = BoardDefinition(i2c: [], gpio: .init(lines: ["A"]))
        #expect(try BoardDraft(emptyBus).definition() == emptyBus)
        #expect(try BoardDraft.first.definition().gpio?.wires == [["LED", "SENSE"]])
    }

    @Test func wiresFollowTheirLines() throws {
        var draft = draft(["A", "B", "C"], [["A", "B"]])
        let ids = draft.lines.map(\.id)
        draft.rename(ids[0], to: "B")
        #expect(throws: BoardDefinition.Problem.duplicateName("B")) { try draft.definition() }
        draft.rename(ids[1], to: "A")
        draft.move(ids[1], by: 1)
        draft.move(ids[1], by: 1)
        #expect(try draft.definition().gpio == .init(lines: ["B", "C", "A"], wires: [["B", "A"]]))
        draft.connect(ids[2], to: ids[0])
        #expect(try draft.definition().gpio?.wires == [["B", "C"]])
        draft.connect(ids[2], to: nil)
        #expect(draft.lines.allSatisfy { $0.peer == nil })
        draft.connect(ids[0], to: ids[1])
        draft.removeLine(ids[1])
        #expect(try draft.definition().gpio == .init(lines: ["B", "C"]))
    }

    @Test func aLineHasAWireOrARealPart() throws {
        let definition = BoardDefinition(gpio: .init(lines: ["A", "B", "C"], wires: [["A", "B"]], pins: ["C": .gp27]))
        var draft = BoardDraft(definition)
        #expect(try draft.definition() == definition)
        let ids = draft.lines.map(\.id)
        draft.connect(ids[0], to: .gp27)  // From C, and off the wire to B.
        #expect(try draft.definition().gpio == .init(lines: ["A", "B", "C"], pins: ["A": .gp27]))
        draft.rename(ids[0], to: "READY")
        draft.connect(ids[1], to: .gp15)
        #expect(try draft.definition().gpio == .init(lines: ["READY", "B", "C"], pins: ["READY": .gp27, "B": .gp15]))
        draft.connect(ids[2], to: ids[0])
        #expect(try draft.definition().gpio == .init(lines: ["READY", "B", "C"], wires: [["READY", "C"]], pins: ["B": .gp15]))
        draft.connect(ids[1], to: nil)
        #expect(try draft.definition().gpio?.pins == nil)
    }

    @Test func thePinsAreOfOneBoard() throws {
        #expect(USBBoard.Kind.allCases.flatMap(\.pins) == BoardDefinition.Pin.allCases)
        #expect(BoardDefinition.Pin.allCases.map(\.index) == [0, 1, 2, 3, 0, 1, 2, 3])
        #expect(BoardDefinition.Pin.allCases.filter(\.canBeOutput) == [.gp14, .gp26, .atomG5])
        func definition(_ pins: [String: BoardDefinition.Pin], real: [UInt8]? = nil) -> BoardDefinition {
            BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], real: real, gpio: .init(lines: ["A", "B"], pins: pins))
        }
        #expect(throws: BoardDefinition.Problem.pinsOfTwoBoards) { try definition(["A": .gp14, "B": .atomG5]).validate() }
        #expect(throws: BoardDefinition.Problem.clockIsLine(.atomG1)) { try definition(["A": .atomG1], real: [0x48]).validate() }
        try definition(["A": .atomG41, "B": .atomG6], real: [0x48]).validate()
        let socket = definition(["A": .atomG1, "B": .atomG41])
        try socket.validate()
        #expect(socket.clockLine == .atomG1 && socket.gpio?.board == .atomS3Lite)
        #expect(definition(["A": .gp14]).gpio?.board == .rp2040Zero && definition([:]).gpio?.board == nil)
        // The names are in the files. An older version refuses one that it doesn't know, as this one does.
        let data = try JSONEncoder().encode(socket), text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""A":"atomG1""#))
        #expect(try JSONDecoder().decode(BoardDefinition.self, from: data) == socket)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BoardDefinition.self, from: Data(text.replacing("atomG41", with: "atomG99").utf8))
        }
    }

    @Test func newRowsAreUsableAsTheyAre() throws {
        var draft = draft(["GPIO1"])
        draft.addLine()
        #expect(draft.lines.map(\.name) == ["GPIO1", "GPIO2"])
        for _ in 0..<5 { draft.addSensor() }
        #expect(try draft.definition().i2c?.map(\.address) == [0x48, 0x49, 0x4A, 0x4B])
        #expect(draft.freeAddress == nil)
    }

    /// Except for a bus, when there would be nothing: all its parts can be real ones.
    @Test func withoutRowsThereIsNoDevice() throws {
        var draft = draft(["A"])
        #expect(try draft.definition().i2c == nil)
        draft.removeLine(draft.lines[0].id)
        #expect(try draft.definition() == BoardDefinition(i2c: []))
        draft.addSensor()
        #expect(try draft.definition().gpio == nil)
    }

    @Test(arguments: [("-55", -55.0), ("150", 150), (" 1,5 ", 1.5), ("-55.1", nil), ("150.1", nil), ("", nil), ("-", nil), ("nan", nil), ("25 C", nil)] as [(String, Double?)])
    func readsTheTypedTemperature(text: String, celsius: Double?) throws {
        var draft = BoardDraft.first
        draft.sensors[0].celsius = text
        if let celsius {
            #expect(try draft.definition().i2c?[0].celsius == celsius)
        } else {
            #expect(throws: BoardDefinition.Problem.badTemperature(address: 0x48)) { try draft.definition() }
        }
    }
}

struct BoardFileTests {
    private let dir = FileManager.default.temporaryDirectory.appending(path: "hanalima-board-\(UUID().uuidString)")
    private let id = UUID()

    @Test(arguments: [
        (#"{"version": 1, "i2c": [{"type": "tmp117", "address": 72, "celsius": 25.0}]}"#, true),
        (#"{"version": 1, "i2c": [], "gpio": {"lines": ["A"]}}"#, true),
        (#"{"version": 1, "i2c": [{"type": "tmp117", "address": 72, "celsius": 25, "label": "x"}]}"#, false),
        (#"{"version": 1, "i2c": [{"type": "tmp117", "address": 72, "celsius": 25}], "dial": 72}"#, false),
        (#"{"version": 1, "i2c": [], "note": "x"}"#, false),
    ])
    func noticesKeysItWouldLose(json: String, isComplete: Bool) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(json.utf8).write(to: BoardDefinition.url(instanceDir: dir, id: id))
        #expect(try BoardDefinition.read(instanceDir: dir, id: id).isComplete == isComplete)
    }

    @Test func savesOnlyWhatTheDriverCanLoad() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = try BoardDraft.first.definition()
        try good.save(instanceDir: dir, id: id, replacing: false)
        #expect(try BoardDefinition.load(instanceDir: dir, id: id) == good)
        #expect(throws: BoardDefinition.Problem.lineCount) {
            try BoardDefinition(gpio: .init(lines: [])).save(instanceDir: dir, id: id, replacing: true)
        }
        #expect(throws: (any Error).self) { try good.save(instanceDir: dir, id: id, replacing: false) }
        #expect(try BoardDefinition.load(instanceDir: dir, id: id) == good)
    }

    @Test func theSettingKeepsTheOtherDriverOptions() throws {
        let inherited = try JSONValue.parseYAML("vmOpts: {hanalima: {usernet: false}}")
        let original = InstanceConfig(raw: .object([:]), effective: inherited)
        var config = original
        config.board = .string("x")
        #expect(config.setExpressions(comparedTo: original) == [".vmOpts.hanalima = \(JSONValue.object(["usernet": .bool(false)]).jsonText)", #".vmOpts.hanalima.board = "x""#])
        #expect(original.setExpressions(comparedTo: config).last == "del(.vmOpts.hanalima.board)")
    }
}

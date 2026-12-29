// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

import Testing

@testable import CortaTerminal

/// Printable text, the C0 controls, cursor movement and erase,
/// asserted cell by cell. The golden files cover the same ground as whole
/// screens; these assert the details a dump comparison hides.
@Suite("Performer")
struct PerformerTests {
    private func terminal(
        _ source: String,
        rows: Int = 4,
        columns: Int = 10
    ) throws -> Terminal {
        var terminal = Terminal(rows: rows, columns: columns)
        terminal.feed(try Golden.decode(source))
        return terminal
    }

    // MARK: - Text and C0

    @Test("printable text lands in consecutive cells")
    func printableText() throws {
        let terminal = try self.terminal("hi")
        #expect(terminal.grid.cursor == Cursor(row: 0, column: 2))
        #expect(terminal.grid[0, 0].scalar == 0x68)
        #expect(terminal.grid[0, 1].scalar == 0x69)
        #expect(terminal.grid[0, 2] == .blank)
    }

    /// LF moves down without changing the column — the reason a program that
    /// prints "\n" without "\r" produces a staircase.
    @Test("line feed keeps the column, carriage return resets it")
    func lineFeedAndCarriageReturn() throws {
        var terminal = try self.terminal("abc\\n")
        #expect(terminal.grid.cursor == Cursor(row: 1, column: 3))

        terminal.feed(try Golden.decode("\\r"))
        #expect(terminal.grid.cursor == Cursor(row: 1, column: 0))
    }

    @Test("tab advances to the next eighth column")
    func tab() throws {
        let terminal = try self.terminal("a\\tb", columns: 20)
        #expect(terminal.grid[0, 0].scalar == 0x61)
        #expect(terminal.grid[0, 8].scalar == 0x62)
        #expect(terminal.grid.cursor == Cursor(row: 0, column: 9))
    }

    @Test("backspace moves left without erasing")
    func backspace() throws {
        let terminal = try self.terminal("ab\\b")
        #expect(terminal.grid.cursor == Cursor(row: 0, column: 1))
        #expect(terminal.grid[0, 1].scalar == 0x62)
    }

    /// A UTF-8 character split across two chunks is one character, and the
    /// cursor advances once. (Narrow on purpose — é is a two-byte width-1
    /// scalar; the wide case lives in the character-width tests.)
    @Test("a character split across two feeds is one cell")
    func splitCharacter() throws {
        var terminal = Terminal(rows: 2, columns: 10)
        terminal.feed([0xC3])
        #expect(terminal.grid.cursor == Cursor(row: 0, column: 0))
        terminal.feed([0xA9])
        #expect(terminal.grid[0, 0].scalar == 0xE9)
        #expect(terminal.grid.cursor == Cursor(row: 0, column: 1))
    }

    // MARK: - Cursor

    @Test("CUP is one-based and clamped to the screen")
    func cursorPosition() throws {
        #expect(try terminal("\\e[3;5H").grid.cursor == Cursor(row: 2, column: 4))
        // Both parameters default to 1: home.
        #expect(try terminal("\\e[3;5H\\e[H").grid.cursor == Cursor(row: 0, column: 0))
        #expect(try terminal("\\e[99;99H").grid.cursor == Cursor(row: 3, column: 9))
        // HVP has the same meaning as CUP.
        #expect(try terminal("\\e[2;2f").grid.cursor == Cursor(row: 1, column: 1))
    }

    @Test("the relative movements default to one and stop at the edges")
    func relativeMovement() throws {
        #expect(try terminal("\\e[3;5H\\e[A").grid.cursor == Cursor(row: 1, column: 4))
        #expect(try terminal("\\e[3;5H\\e[2B").grid.cursor == Cursor(row: 3, column: 4))
        #expect(try terminal("\\e[3;5H\\e[3C").grid.cursor == Cursor(row: 2, column: 7))
        #expect(try terminal("\\e[3;5H\\e[2D").grid.cursor == Cursor(row: 2, column: 2))

        // Clamped, not wrapped, and a hostile parameter is still clamped.
        #expect(try terminal("\\e[3;5H\\e[99A").grid.cursor == Cursor(row: 0, column: 4))
        #expect(try terminal("\\e[3;5H\\e[99999999D").grid.cursor == Cursor(row: 2, column: 0))
    }

    /// `CSI ? 25 h` is not `CSI 25 h`. A sequence with a private marker or an
    /// intermediate is a different sequence, and an unimplemented one is
    /// ignored rather than guessed at.
    @Test("a private marker or intermediate is not treated as the plain form")
    func privateSequencesAreIgnored() throws {
        #expect(try terminal("\\e[3;5H\\e[?2A").grid.cursor == Cursor(row: 2, column: 4))
        #expect(try terminal("\\e[3;5H\\e[2 A").grid.cursor == Cursor(row: 2, column: 4))
    }

    // MARK: - Erase

    @Test("erase in line respects the mode and leaves the cursor")
    func eraseInLine() throws {
        let toEnd = try terminal("abcdef\\e[1;3H\\e[K")
        #expect(toEnd.grid.cursor == Cursor(row: 0, column: 2))
        #expect(toEnd.grid[0, 1].scalar == 0x62)
        #expect(toEnd.grid[0, 2] == .blank)

        let toStart = try terminal("abcdef\\e[1;3H\\e[1K")
        #expect(toStart.grid[0, 2] == .blank)
        #expect(toStart.grid[0, 3].scalar == 0x64)

        let whole = try terminal("abcdef\\e[1;3H\\e[2K")
        #expect(whole.grid.line(0).isEmpty)
        #expect(whole.grid.cursor == Cursor(row: 0, column: 2))
    }

    @Test("erase in display respects the mode")
    func eraseInDisplay() throws {
        let source = "aaa\\r\\nbbb\\r\\nccc\\r\\nddd"

        let toEnd = try terminal(source + "\\e[2;2H\\e[J")
        #expect(toEnd.grid[1, 0].scalar == 0x62)
        #expect(toEnd.grid[1, 1] == .blank)
        #expect(toEnd.grid.line(2).isEmpty)

        let toStart = try terminal(source + "\\e[2;2H\\e[1J")
        #expect(toStart.grid.line(0).isEmpty)
        #expect(toStart.grid[1, 1] == .blank)
        #expect(toStart.grid[1, 2].scalar == 0x62)
        #expect(toStart.grid[2, 0].scalar == 0x63)

        let whole = try terminal(source + "\\e[2;2H\\e[2J")
        for row in 0..<4 { #expect(whole.grid.line(row).isEmpty) }
        #expect(whole.grid.cursor == Cursor(row: 1, column: 1))
    }

    /// An unimplemented sequence must not corrupt the screen or the stream.
    @Test("an unknown sequence is skipped and the text after it prints")
    func unknownSequencesAreSkipped() throws {
        let terminal = try self.terminal("a\\e[12345;6789zb")
        #expect(terminal.grid[0, 0].scalar == 0x61)
        #expect(terminal.grid[0, 1].scalar == 0x62)
        #expect(terminal.grid.cursor == Cursor(row: 0, column: 2))
    }
}

/// SGR, asserted on the cell rather than through a dump.
///
/// ECMA-48 §8.3.117 for the base codes; xterm's ctlseqs "Character
/// Attributes" for 90–107 and the 38/48 extended forms.
@Suite("SGR")
struct SGRTests {
    private func cell(_ source: String, row: Int = 0, column: Int = 0) throws -> Cell {
        var terminal = Terminal(rows: 4, columns: 20)
        terminal.feed(try Golden.decode(source))
        return terminal.grid[row, column]
    }

    @Test("the ANSI colours set the foreground and background")
    func ansiColours() throws {
        #expect(try cell("\\e[31mx").foreground == .indexed(1))
        #expect(try cell("\\e[37mx").foreground == .indexed(7))
        #expect(try cell("\\e[44mx").background == .indexed(4))
        // 90–97 and 100–107 are the bright halves of the same palette.
        #expect(try cell("\\e[91mx").foreground == .indexed(9))
        #expect(try cell("\\e[107mx").background == .indexed(15))
    }

    @Test("256-colour and 24-bit forms set the exact colour")
    func extendedColours() throws {
        #expect(try cell("\\e[38;5;208mx").foreground == .indexed(208))
        #expect(try cell("\\e[48;5;16mx").background == .indexed(16))
        #expect(try cell("\\e[38;2;10;20;30mx").foreground == .rgb(10, 20, 30))
        #expect(try cell("\\e[48;2;255;0;127mx").background == .rgb(255, 0, 127))
        // Components are clamped, not truncated by wrapping.
        #expect(try cell("\\e[38;2;999;999;999mx").foreground == .rgb(255, 255, 255))
        #expect(try cell("\\e[38;5;999mx").foreground == .indexed(255))
    }

    @Test("attributes accumulate and turn off individually")
    func attributes() throws {
        #expect(try cell("\\e[1mx").attributes == .bold)
        #expect(try cell("\\e[1;4;7mx").attributes == [.bold, .underline, .reverse])
        #expect(try cell("\\e[1;4m\\e[24mx").attributes == .bold)
        #expect(try cell("\\e[1;2m\\e[22mx").attributes == [])
        #expect(try cell("\\e[3;9m\\e[23mx").attributes == .strikethrough)
    }

    /// SGR 0 and the empty-parameter form `CSI m`, which `git log --color`
    /// emits, both reset everything.
    @Test("reset clears colours and attributes")
    func reset() throws {
        #expect(try cell("\\e[1;31;44m\\e[0mx") == Cell(scalar: 0x78))
        #expect(try cell("\\e[1;31;44m\\e[mx") == Cell(scalar: 0x78))
        // 39 and 49 reset one channel each, leaving the other and the
        // attributes alone.
        let partial = try cell("\\e[1;31;44m\\e[39mx")
        #expect(partial.foreground == .default)
        #expect(partial.background == .indexed(4))
        #expect(partial.attributes == .bold)
    }

    /// `4:n` picks the underline's style; `21` is double; `24` clears any.
    @Test("underline styles: single, double, curly, and off")
    func underlineStyles() throws {
        #expect(try cell("\\e[4:1mx").attributes == .underline)
        #expect(try cell("\\e[4:2mx").attributes == [.underline, .doubleUnderline])
        #expect(try cell("\\e[21mx").attributes == [.underline, .doubleUnderline])
        #expect(try cell("\\e[4:3mx").attributes == [.underline, .curlyUnderline])
        // Dotted and dashed draw single.
        #expect(try cell("\\e[4:4mx").attributes == .underline)
        #expect(try cell("\\e[4:3m\\e[4:0mx").attributes == [])
        #expect(try cell("\\e[4:3m\\e[24mx").attributes == [])
        // A plain 4 after a curly one is single again.
        #expect(try cell("\\e[4:3m\\e[4mx").attributes == .underline)
        // Sub-parameters belong to their code: 1 after `4:3` is bold.
        #expect(try cell("\\e[4:3;1mx").attributes == [.underline, .curlyUnderline, .bold])
    }

    /// The ITU T.416 colon forms, with and without a colour-space id.
    @Test("colon colour forms set the exact colour")
    func colonColours() throws {
        #expect(try cell("\\e[38:5:208mx").foreground == .indexed(208))
        #expect(try cell("\\e[38:2::10:20:30mx").foreground == .rgb(10, 20, 30))
        #expect(try cell("\\e[48:2:10:20:30mx").background == .rgb(10, 20, 30))
        // A malformed one sets nothing and the codes after it still apply.
        let malformed = try cell("\\e[38:2:1;1mx")
        #expect(malformed.foreground == .default)
        #expect(malformed.attributes == .bold)
    }

    @Test("an empty colour operand leaves the pen alone",
          arguments: ["48:2::32:40", "38:2:1::3", "58:2::1:2:", "38:5:", "48;2;1;;3", "38;5;", "58;2;;2;3"])
    func missingColourOperand(_ parameters: String) throws {
        let bytes = try Golden.decode("\\e[1;33;41mA\\e[\(parameters)mB\\e[38;2;0;1;0mC")
        for chunk in [1, 3, bytes.count] {
            var terminal = Terminal()
            for offset in stride(from: 0, to: bytes.count, by: chunk) {
                terminal.feed(bytes[offset..<min(offset + chunk, bytes.count)])
            }
            let previous = terminal.grid[0, 0]
            let current = terminal.grid[0, 1]
            #expect(current.scalar == 66)
            #expect(current.attributes == .bold)
            #expect(current.background == previous.background)
            #expect(current.foreground == previous.foreground)
            #expect(current.underlineColorID == 0)
            #expect(terminal.grid.pen.underlineColorID == 0)
            #expect(terminal.grid[0, 2].foreground == .rgb(0, 1, 0))
        }
    }

    @Test("explicit zero is a component, and an empty colour space is allowed")
    func zeroColourOperand() throws {
        #expect(try cell("\\e[38:2::0:0:0mx").foreground == .rgb(0, 0, 0))
        #expect(try cell("\\e[38:2:0:32:40mx").foreground == .rgb(0, 32, 40))
        #expect(try cell("\\e[48:5:0mx").background == .indexed(0))
        #expect(try cell("\\e[38;5;0mx").foreground == .indexed(0))
        #expect(try cell("\\e[48:2::32:40;1mx").attributes == .bold)
        #expect(try cell("\\e[38:2:0:0:2:3mx").foreground == .rgb(0, 2, 3))
        #expect(try cell("\\e[31m\\e[38;2;1;;3m\\e[38;2;1;0;3mx").foreground == .rgb(1, 0, 3))
    }

    /// The underline colour is not drawn, but its operands must not be read
    /// as attributes: `58;2;r;g;b` once turned on dim.
    @Test("an underline colour is consumed, not read as attributes")
    func underlineColourIsConsumed() throws {
        #expect(try cell("\\e[58;2;1;2;3;4mx").attributes == .underline)
        #expect(try cell("\\e[58;5;2;1mx").attributes == .bold)
        #expect(try cell("\\e[58:2::1:2:3;1mx").attributes == .bold)
    }

    @Test("several codes in one sequence apply left to right")
    func codesApplyInOrder() throws {
        let cell = try cell("\\e[31;1;38;5;99;4mx")
        #expect(cell.foreground == .indexed(99))
        #expect(cell.attributes == [.bold, .underline])
    }

    /// A truncated extended colour is missing the parameters that say what
    /// the colour is. Reading the rest of the sequence as attribute codes
    /// would paint whatever followed; stopping paints nothing.
    @Test("a truncated extended colour is dropped, not misread")
    func truncatedExtendedColour() throws {
        #expect(try cell("\\e[38;5mx").foreground == .default)
        #expect(try cell("\\e[38;2;1;2mx").foreground == .default)
        #expect(try cell("\\e[38mx").foreground == .default)
    }

    @Test("a colon inside a semicolon colour cannot set unrelated attributes",
          arguments: ["38;5;42:7", "48;2;10:20;30;1", "58;5:2;4"])
    func mixedColourSeparators(_ parameters: String) throws {
        var terminal = Terminal()
        terminal.feed(try Golden.decode("\\e[1mA\\e[\(parameters)mB\\e[0mC"))
        let cell = terminal.grid[0, 1]
        #expect(cell.attributes == .bold)
        #expect(cell.foreground == .default)
        #expect(cell.background == .default)
        #expect(terminal.grid[0, 2].attributes.isEmpty)
    }

    @Test("an unknown SGR code is skipped and the rest still applies")
    func unknownCodesAreSkipped() throws {
        #expect(try cell("\\e[1;73;31mx").foreground == .indexed(1))
        #expect(try cell("\\e[1;73;31mx").attributes == .bold)
    }

    /// The pen persists across rows and sequences until something changes
    /// it — this is why a program that forgets to reset colours the rest of
    /// the screen.
    @Test("the pen persists until it is changed")
    func penPersists() throws {
        var terminal = Terminal(rows: 4, columns: 20)
        terminal.feed(try Golden.decode("\\e[32ma\\r\\nb"))
        #expect(terminal.grid[0, 0].foreground == .indexed(2))
        #expect(terminal.grid[1, 0].foreground == .indexed(2))
    }

    /// CHA and friends were missing, and a TUI that lays a line out in
    /// segments — Ink, and so Claude Code — jumps between columns with
    /// `CSI n G` rather than writing runs of spaces. Ignored, every jump did
    /// nothing and each segment landed against the one before it: a whole
    /// screen rendered with its spacing collapsed, "Quick safety check"
    /// arriving as "Quicksafetycheck".
    @Test func absoluteAndRelativePositioningMoveTheCursor() {
        func columns(of input: String) -> String {
            var terminal = Terminal(rows: 3, columns: 20)
            terminal.feed(Array(input.utf8))
            return String(terminal.grid.dump().split(separator: "\n")[2])
        }
        // CHA and HPA: absolute column, one-based on the wire.
        #expect(columns(of: "A\u{1B}[5GB\u{1B}[10GC").contains("A   B    C"))
        #expect(columns(of: "A\u{1B}[5`B\u{1B}[10`C").contains("A   B    C"))
        // HPR: relative, the same motion as CUF.
        #expect(columns(of: "A\u{1B}[4aB").contains("A    B"))

        // VPA and VPR move rows, leaving the column alone.
        var terminal = Terminal(rows: 4, columns: 10)
        terminal.feed(Array("A\u{1B}[3dB".utf8))
        #expect(terminal.grid.cursor.row == 2)
        terminal.feed(Array("\u{1B}[1e".utf8))
        #expect(terminal.grid.cursor.row == 3)
    }

}

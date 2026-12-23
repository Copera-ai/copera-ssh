import Foundation
@testable import TermioCore
import Testing

struct JSONValueNumberTests {
    @Test(arguments: ["9007199254740993", "-9007199254740993", "18446744073709551615", "0", "22", "0.1", "1.5"])
    func codableKeepsEveryDigit(_ lexeme: String) throws {
        let value = try JSONDecoder().decode([JSONValue].self, from: Data("[\(lexeme)]".utf8))
        #expect(value.first?.numberLexeme == lexeme)
        #expect(try JSONEncoder().encode(value) == Data("[\(lexeme)]".utf8))
    }

    @Test func numbersThatADoubleHoldsStayPlain() {
        #expect(JSONValue.number(lexeme: "2.50") == .number(2.5))
        #expect(JSONValue.number(lexeme: "1E3") == .number(1000))
        #expect(JSONValue.number(lexeme: "-0") == .number(0))
        #expect(JSONValue.number(lexeme: "9007199254740993").intValue == nil)
        #expect(JSONValue.string("22").numberLexeme == nil)
    }
}

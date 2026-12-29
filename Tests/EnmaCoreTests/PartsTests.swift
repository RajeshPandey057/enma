import XCTest
@testable import EnmaCore

final class PartsTests: XCTestCase {
    private func steps(_ s: String) -> [String] { Parts.split(s)?.steps.map { "\($0.name)=\($0.value)" } ?? [] }
    private func value(_ name: String, _ s: String) -> String? { Parts.split(s)?.all.first { $0.name == name }?.value }

    func testAddresses() {
        XCTAssertEqual(steps("1600 Amphitheatre Parkway, Mountain View, CA 94043, USA"), ["Line 1=1600 Amphitheatre Parkway", "City=Mountain View", "State=CA", "Postcode=94043", "Country=USA"])
        XCTAssertEqual(value("Country code", "1600 Amphitheatre Parkway, Mountain View, CA 94043, USA"), "US")
        XCTAssertEqual(steps("350 Fifth Avenue\nFloor 21\nNew York, NY 10118\nUnited States"), ["Line 1=350 Fifth Avenue", "Line 2=Floor 21", "City=New York", "State=NY", "Postcode=10118", "Country=United States"])
        XCTAssertEqual(steps("10 Downing Street, London SW1A 2AA, United Kingdom"), ["Line 1=10 Downing Street", "City=London", "Postcode=SW1A 2AA", "Country=United Kingdom"])
        XCTAssertEqual(steps("Flat 402, Sunrise Residency, 5th Cross, Indiranagar, Bengaluru, Karnataka 560038, India"),
                       ["Line 1=Flat 402, Sunrise Residency", "Line 2=5th Cross, Indiranagar", "City=Bengaluru", "State=Karnataka", "Postcode=560038", "Country=India"])
        XCTAssertEqual(steps("Friedrichstraße 123\n10117 Berlin\nGermany"), ["Line 1=Friedrichstraße 123", "City=Berlin", "Postcode=10117", "Country=Germany"])
        XCTAssertEqual(steps("12 Rue de Rivoli, 75004 Paris, France"), ["Line 1=12 Rue de Rivoli", "City=Paris", "Postcode=75004", "Country=France"])
        XCTAssertEqual(steps("Prinsengracht 263, 1016 GV Amsterdam"), ["Line 1=Prinsengracht 263", "City=Amsterdam", "Postcode=1016 GV"])
        XCTAssertEqual(steps("Via Roma, 12, 50123 Firenze, Italia"), ["Line 1=Via Roma, 12", "City=Firenze", "Postcode=50123", "Country=Italia"])
        XCTAssertEqual(value("Country code", "Hauptstraße 5, 1010 Wien, Österreich"), "AT")
    }
    func testPhones() {
        XCTAssertEqual(steps("+91 98765 43210"), ["Country code=+91", "Number=9876543210"])
        XCTAssertEqual(steps("+1 (415) 555-0132"), ["Country code=+1", "Number=4155550132"])
        XCTAssertEqual(value("Area code", "+1 (415) 555-0132"), "415")
        XCTAssertEqual(steps("+44 (0)20 7946 0958"), ["Country code=+44", "Number=2079460958"])
        XCTAssertEqual(steps("00353 1 234 5678 ext. 12"), ["Country code=+353", "Number=12345678", "Extension=12"])
        XCTAssertEqual(value("Number, digits only", "(415) 555-0132"), "4155550132")
        for s in ["192.168.1.100", "2026-12-28", "1234567890", "4111 1111 1111 1111", "10-20-30"] { XCTAssertNil(Parts.phoneParts(s), s) }
    }
    func testSmallThings() {
        XCTAssertEqual(steps("jane.doe@mail.example.com"), ["Before the @=jane.doe", "Domain=mail.example.com"])
        XCTAssertEqual(steps("$1,299.00"), ["Currency=$", "Number=1299.00"])
        XCTAssertEqual(steps("1.299,50 €"), ["Currency=€", "Number=1299.50"])
        XCTAssertEqual(steps("₹1,50,000"), ["Currency=₹", "Number=150000"])
        XCTAssertEqual(steps("USD 45"), ["Currency=USD", "Number=45"])
        XCTAssertEqual(steps("€1.299"), [], "one number or another, depending on the country")
        XCTAssertEqual(steps("ABC 45"), [])
        XCTAssertEqual(steps("28 December 2026, 14:30"), ["Day=28", "Month=12", "Year=2026", "Time=14:30"])
        XCTAssertEqual(steps("2026-12-28T23:30:00Z"), ["Day=28", "Month=12", "Year=2026", "Time=23:30", "Zone=Z"])
        XCTAssertEqual(steps("03/04/2026"), [])
    }
    func testLinksAndSettings() {
        XCTAssertEqual(steps("https://github.com/apple/swift/blob/main/lib/AST/Decl.cpp#L120-L130"), ["Owner=apple", "Repository=swift", "Branch=main", "File=lib/AST/Decl.cpp", "Line=120"])
        XCTAssertEqual(steps("https://github.com/apple/swift/pull/42"), ["Owner=apple", "Repository=swift", "Pull request=42"])
        XCTAssertEqual(steps("https://example.com/a/b"), [])
        let db = Parts.split("postgres://app:s3cret-pw@db.example.com:5432/shop")
        XCTAssertEqual(db?.steps.map(\.value), ["db.example.com", "5432", "app", "s3cret-pw", "shop"])
        XCTAssertEqual(db?.all.filter(\.hidden).map(\.name), ["Password"])
        let env = Parts.split("# local\nexport HOST=\"localhost\"\nPORT=8080\nAPI_TOKEN=abc123def", code: true)
        XCTAssertEqual(env?.steps.map(\.value), ["localhost", "8080", "abc123def"])
        XCTAssertEqual(env?.all.filter(\.hidden).map(\.name), ["API_TOKEN"])
        XCTAssertEqual(steps("{\"name\": \"Jane\", \"age\": 30, \"admin\": true, \"tags\": [1]}"), ["name=Jane", "age=30", "admin=true"])
        XCTAssertEqual(steps("Name: Jane Doe\nCity: Berlin"), ["Name=Jane Doe", "City=Berlin"])
    }
    func testCells() {
        XCTAssertEqual(steps("Jane\t30\tBerlin"), ["Cell 1=Jane", "Cell 2=30", "Cell 3=Berlin"])
        XCTAssertEqual(steps("Name\tAge\nJane\t30\n"), ["Name=Jane", "Age=30"])
        XCTAssertNil(Parts.split("if a {\n\treturn b\n}", code: true))
    }
    func testLists() {
        XCTAssertEqual(steps("- `pandeyrajesh`\n- `rajesh.pandey.in`\n- `rajeshpandey.me`"), ["Item 1=pandeyrajesh", "Item 2=rajesh.pandey.in", "Item 3=rajeshpandey.me"])
        XCTAssertEqual(steps("1. First\n2. **Second** one\n10) [Third](https://example.com)"), ["Item 1=First", "Item 2=Second one", "Item 3=Third"])
        XCTAssertEqual(steps("- [ ] milk\n- [x] eggs"), ["Item 1=milk", "Item 2=eggs"])
        XCTAssertEqual(steps("• snake_case_name\n• 2 * 3 * 4"), ["Item 1=snake_case_name", "Item 2=2 * 3 * 4"])
        XCTAssertEqual(steps("**Friendly**\n- one\n  goes on\n  - inner\n\nMore\n- two"), ["Item 1=one goes on", "Item 2=inner", "Item 3=two"])
        XCTAssertEqual(steps("- jane@acme.com\n- joe@acme.com"), ["Item 1=jane@acme.com", "Item 2=joe@acme.com"])
        XCTAssertEqual(Parts.split("- one\n- ghp_" + String(repeating: "a1B2", count: 9))?.all.map(\.hidden), [false, true])
        for s in ["Some text\nand more\n- one\n- two", "- only one", "```\n- a\n- b\n```", "one\ntwo\nthree"] { XCTAssertNil(Parts.split(s), s) }
        XCTAssertEqual(Parts.lines("one\n\n  two \n")?.steps.map(\.value), ["one", "two"])
        XCTAssertNil(Parts.lines("one"))
    }
    func testContacts() {
        XCTAssertEqual(steps("Jane Doe\nSenior Engineer\nAcme Ltd\n+1 415 555 0132\njane@acme.com\n350 Fifth Avenue, New York, NY 10118"),
                       ["First name=Jane", "Last name=Doe", "Company=Acme Ltd", "Other line=Senior Engineer", "Email=jane@acme.com", "Phone=+1 415 555 0132", "Line 1=350 Fifth Avenue", "City=New York", "State=NY", "Postcode=10118"])
        XCTAssertEqual(steps("Jane Doe <jane@acme.com>"), ["First name=Jane", "Last name=Doe", "Email=jane@acme.com"])
        XCTAssertEqual(steps("Best regards,\nJuan Carlos Ortiz\nTel: +34 612 345 678\nEmail: juan@example.es"), ["Name=Juan Carlos Ortiz", "Email=juan@example.es", "Phone=+34 612 345 678"])
        XCTAssertEqual(steps("Erika Muster\nHauptstr. 5\n80331 München"), ["First name=Erika", "Last name=Muster", "Line 1=Hauptstr. 5", "City=München", "Postcode=80331"])
    }
    func testLeavesOrdinaryTextAlone() {
        for s in ["Please call me at five about the report", "Order 5, 12345 Units shipped", "hello world", "let x = 5", "see https://example.com for more", "func a() {\n  return 1\n}", "12345", "3.14159", "Total: 45"] {
            XCTAssertNil(Parts.split(s), "\(s) gave \(steps(s))")
        }
    }
    func testIsQuick() {
        let s = String(repeating: "Some ordinary words, with 12 numbers and more. ", count: 100)
        _ = Parts.split("Hauptstraße 5, 1010 Wien, Österreich")
        let t = Date(); for _ in 0..<20 { _ = Parts.split(s) }
        let each = Date().timeIntervalSince(t) / 20 * 1000
        print("split: \(each) ms"); XCTAssertLessThan(each, 60)
    }
}

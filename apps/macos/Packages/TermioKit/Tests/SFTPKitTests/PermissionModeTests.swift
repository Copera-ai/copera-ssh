@testable import SFTPKit
import Testing

struct PermissionModeTests {
    @Test func octalRoundTrip() {
        var mode = PermissionMode(mode: FileMode.directory | 0o755)
        #expect(mode.mode == 0o755)
        #expect(mode.octal == "755")
        #expect(mode.symbolic == "rwxr-xr-x")
        let ok0640 = mode.setOctal("0640")
        #expect(ok0640)
        #expect(mode.octal == "640")
        let ok4755 = mode.setOctal("4755")
        #expect(ok4755)
        #expect(mode.octal == "4755")
        #expect(mode.setuid && !mode.setgid && !mode.sticky)
        let ok007 = mode.setOctal("007")
        #expect(ok007)
        #expect(mode.octal == "007")
        for bad in ["", "75", "12345", "789", "abc", "-644"] {
            let accepted = mode.setOctal(bad)
            #expect(!accepted, "\(bad)")
        }
        #expect(mode.octal == "007")
    }

    @Test func checkboxesMapToBits() {
        var mode = PermissionMode(mode: 0)
        for who in PermissionMode.Who.allCases {
            for bit in PermissionMode.Bit.allCases {
                #expect(!mode[who, bit])
            }
        }
        mode[.owner, .read] = true
        mode[.owner, .write] = true
        mode[.group, .read] = true
        mode[.others, .execute] = true
        #expect(mode.octal == "641")
        #expect(mode.symbolic == "rw-r----x")
        mode[.owner, .write] = false
        #expect(mode.mode == 0o441)
        mode.sticky = true
        mode.setgid = true
        #expect(mode.octal == "3441")
        mode.setgid = false
        #expect(mode.octal == "1441")
    }

    @Test func symbolicSpecialBits() {
        #expect(FileMode.symbolic(FileMode.regular | 0o4755) == "-rwsr-xr-x")
        #expect(FileMode.symbolic(FileMode.regular | 0o4644) == "-rwSr--r--")
        #expect(FileMode.symbolic(FileMode.directory | 0o2775) == "drwxrwsr-x")
        #expect(FileMode.symbolic(FileMode.directory | 0o1777) == "drwxrwxrwt")
        #expect(FileMode.symbolic(FileMode.directory | 0o1776) == "drwxrwxrwT")
        #expect(FileMode.symbolic(FileMode.symlink | 0o777) == "lrwxrwxrwx")
        #expect(PermissionMode(mode: 0o1777).symbolic == "rwxrwxrwt")
    }
}

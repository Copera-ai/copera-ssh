import Testing

@Suite struct AccountNoticeTests {
    @Test func whatWentWrongIsNotShownAsDone() {
        let moved: AccountNotice = "3 items moved."
        #expect(moved.symbol == "checkmark.circle.fill" && moved.text == "3 items moved.")
        #expect(AccountNotice.warning(HeldCopy.moveStopped(from: "Personal", to: "Team")).symbol == "exclamationmark.triangle.fill")
    }

    @Test func aMoveOfAnotherAccountIsOfferedAndNotTriedAgain() {
        let problem = MoveProblem(question: .ofAnotherAccount)
        #expect(HeldCopy.moveButton(problem) == "Move them here" && HeldCopy.moveButton(MoveProblem()) == "Try again")
        #expect(HeldCopy.moveMessage(problem) == "They have not all arrived there. They are still on this Mac.")
    }

    @Test func bothVersionsOfAnItemAreMentioned() {
        #expect(HeldCopy.moved(items: 0, vaults: 0, copies: 0) == nil)
        #expect(HeldCopy.moved(items: 1, vaults: 0, copies: 0) == "1 local item moved into your personal vault.")
        #expect(HeldCopy.moved(items: 3, vaults: 1, copies: 1)
            == "3 local items and 1 vault moved into your account. 1 had another version there and was kept as a copy.")
    }

    @Test func onlyAChangedVaultHasAnotherWayToGoOn() {
        let problem = MoveProblem(names: ["Team"], question: .vaultChanged)
        #expect(HeldCopy.moveTitle(problem) == "Team is shared or has a new owner")
        #expect(HeldCopy.moveButton(problem) == "Use a new vault" && HeldCopy.moveAlternative(problem) == "Continue there")
        #expect(HeldCopy.moveAlternative(MoveProblem(question: .ofUnknownAccount)) == nil)
        #expect(HeldCopy.moveButton(MoveProblem(question: .ofUnknownAccount)) == "Move them here")
    }
}

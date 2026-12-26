# MoneyUp 0.7.8

Open Today → Weekly review & bills.

- Bank reconciliation groups matching bank rows by account, currency, day,
  signed amount and normalized payee. Verify posted charges and purchase
  count. A reversal requires explicit confirmation. Nothing is merged.
- Money to recover tracks a refund, deposit, reimbursement or shared bill.
  Enter the amount manually or take a snapshot of a recent expense. Enter
  the merchant currency when it differs from the account currency. Confirm
  only new bank credits. Pending amounts do not reduce cash outflow.
- In a shared bill, add friends in an agreed order. The payer is included.
  Extra cents go to the payer first. Record repayments from each friend,
  including partial ones. Apply a refund to everyone or one person. Reverse
  the last confirmation to correct a mistake. A later refund can reopen
  a settled item. The comparison with the original rate is informational.
- Which account to use appears with eligible SGD and MYR assets. Enter
  a quote for each account, any additional reserves and the next payday.
  Only active expenses from the reporting day up to but excluding payday
  are reserved. Unresolved earlier bills need review. No income, future
  repayment or external rate feed is assumed.

## Boundaries

Follow-ups are saved inside the encrypted profile using existing serialized
profile writes. Older profiles default to an empty list. Each book holds up
to 64 items, each with up to 11 friends plus the payer and 64 confirmations.
Remove settled items to free space. The original expense is a snapshot.
Removing it, editing it or recording a refund in the journal does not
change a follow-up. Confirmations, reminders by expected date in the list
and payment comparisons do not send notifications, initiate payments,
read bank credentials or silently post journal entries.

## Acceptance checks using fictional data

1. Confirm MYR 204 for SGD 60, divided among three people, with SGD 15
   expected back. After one friend pays MYR 68, net outflow is MYR 136.
   When SGD 15 actually returns as MYR 49.80, net outflow is MYR 86.20,
   personal cost is MYR 51.40 and the amounts to return and receive are
   MYR 16.60 and MYR 51.40. Test a targeted refund and undo.
2. With MYR 430 and SGD 180, reserve MYR 300 and SGD 100. Quotes of MYR 204
   and SGD 60 leave a MYR 74 shortfall and SGD 20 remaining. Change the
   selected account, payday and reserve. Verify the single-currency case.
3. Reopen the book, hide amounts, lock, switch books and restore a backup.
   Names, amounts and status must only appear in the unlocked original book.
   Check English, Simplified Chinese, large text and VoiceOver.
4. Compare two same-day debits at different merchants, two identical
   purchases, a confirmed reversal and a repeated file. Confirm that a
   check and a follow-up alone never change the ledger balance.
5. Save an expense, start typing a second amount and undo the first
   entry. The confirmation should stay available for an extra six seconds
   during active entry, and the next amount should survive the undo.

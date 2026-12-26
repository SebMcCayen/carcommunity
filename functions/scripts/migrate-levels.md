# CarCommunity levels launch

The script defaults to a read-only simulation. Use application default credentials for the specified project. The migration never writes the Kronpoäng ledger.

```bash
cd functions
npm ci
npm run build
node scripts/migrate-levels.mjs --project PROJECT_ID --cutoff YYYY-MM-DDTHH:MM:00Z
```

The report uses counts by default. Use `--details` to include unlabelled rows for accounts, with their balance, projected XP, projected level and the evidence available for delmålen. Review the distribution, the highest balances and the possible evidence gaps. Firestore friendship records establish which friendships are present at the cutoff. Removed friendships cannot show that five were held simultaneously. A higher Konvojledare badge count can reflect the existing badge's lower participation requirement.

1. Rehearse on an emulator or staging project. On staging, verify XP writes with both new clients and verify that older app versions can still read their KP account and complete attendance. Confirm that Firestore historical reads at the cutoff work.
2. With the server and rules deployed, choose an agreed future UTC minute. Run the command with `--prepare` to record it. It cannot replace another launch. Use `--cancel` with that exact cutoff to withdraw the schedule before it starts.
3. Before the cutoff, the simulation previews the current evidence and the planned cutoff. After the cutoff, run it again to preview the fixed snapshot. Compare the output before applying.
4. Run with `--apply` after the cutoff passes. Apply checks the prepared cutoff and performs a full preview before the first account write. A ledger discrepancy or unidentified earning needs review. Historic friendship, attendance and convoy gaps are reported. Import only verifies what the snapshot supports.
5. Run the same command without `--apply` afterward. The remaining planned count should be zero. Accounts created after the cutoff get live XP and have no historical seed. The per-account import marker makes retries safe after partial execution.

Firestore's historical read window for the required microsecond precision is one hour. Apply and any required retries must fit inside it.

The script uses a single Firestore snapshot immediately before the cutoff. Ledger eligibility is determined by the commit timestamp. For example, a KP reward committed after the cutoff by a delayed trigger is absent from the historical snapshot. Its old activity is outside live XP eligibility, but the KP itself remains in the wallet. The points-to-XP ratio is three, rounded down, capped at 4,700 starting XP. Any live XP already recorded inside the account is added to the seed within the 10,400 cap. Week counters stay intact and the account transaction updates the public level together with private progress. The transaction preserves stronger live delmål and keeps pre-cutoff convoy credit separate from live convoy credit.

If a migration run is interrupted, keep the cutoff and resume with the same arguments. To recover from a UI issue after the cutoff, roll back the client display and preserve XP data and the cutoff while correcting the issue. If there is a backend issue that makes it unsafe to continue, stop the affected writers and capture the Firestore state before repair. Replacing the cutoff or deleting level records after XP activity starts would lose part of the history.

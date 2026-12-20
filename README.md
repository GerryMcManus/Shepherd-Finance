<p align="center">
  <img src="Sources/Shepherd.png" alt="Shepherd Finance dog logo" width="148">
</p>
<h1 align="center">Shepherd Finance</h1>
<p align="center">A local-first macOS app for tracking cash flow, account balances, and investments.</p>

**Work in progress.** Shepherd Finance imports CSV exports, keeps a local encrypted ledger, and lets you ask questions about it using a local model. It has no bank login or automatic account sync. The security flow has not been independently audited. Start with fictional data.

## What works

| View | What you can do |
| --- | --- |
| Dashboard | Review recorded balances and cash flow. Set a credit union checking or savings balance manually. |
| Transactions | Import bank, credit union, and brokerage CSV files. Search by merchant or category. |
| Portfolio | Preview a brokerage positions snapshot, choose one account, and replace its holdings. |
| Analyst | Get a plain-English answer from local Qwen and expand the underlying data or read-only SQL. |
| Security | Export a password-protected backup of the database key. Recover a missing key from the lock screen. |

## Run on a Mac

Use macOS 14 or later and Xcode with Swift 6 and support for Xcode 16 project files.

1. Open **LocalFinanceApp.xcodeproj** in Xcode. Select **LocalFinanceApp** and **My Mac**. The package in the same directory is used for tests.
2. Set your signing team in a local file named `Config/Local.xcconfig`. Replace the placeholder below. If your team needs a different bundle ID for a new installation, add a unique `PRODUCT_BUNDLE_IDENTIFIER` in that same file. Git ignores this file.

   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ```

3. Let Xcode resolve dependencies, then press **⌘R**. Choose **Unlock** and use Touch ID or your Mac password. A local ad hoc signature can cause Keychain error `-34018`.
4. Optional for Analyst only, install [Ollama](https://ollama.com), run `ollama pull qwen3.5:9b`, and start the local service. The analyst sends your question and schema to `127.0.0.1:11434`. A retry can include the previous query and SQLite diagnostic. For nonempty results, Qwen receives the question, executed SQL and up to 50 result rows (8 KB) locally to write the answer. Partial summaries are labeled. Check the generated SQL and results before relying on them.

**Upgrading an existing installation?** Keep the original signing team and bundle identifier to preserve Keychain access. The app still uses the internal name `LocalFinanceApp` for its storage and key identity.

## Import a statement

- **Transactions → Import CSV** lets you choose a CSV format, account, and file. Choose **Bank** for transaction dates and debit/credit columns, **Credit union** for posting dates and amounts, or **Brokerage** for activity with run dates. Use a consistent account name for repeat imports. Only use posted credit union transactions. Check for duplicates across overlapping exports. Transaction imports leave balances unchanged.
- **Show Inbox in Finder** opens `~/Library/Application Support/LocalFinanceApp/Inbox/`. The app watches this folder after unlock. Wait for each file to finish copying, then select it and confirm the import. Original files stay in place and remain readable outside the encrypted database.
- **Portfolio → Import Brokerage Positions** expects a complete USD Positions export. Select and verify each account separately. Import replaces its previous holdings and sets its balance to the sum of exported values, including cash positions. An incomplete export or omitted liabilities can make this differ from the brokerage balance.

If you already have named institutions, select the original **Local institution** when importing transactions or positions for an existing account. These labels come from your encrypted database. The CSV format determines how the app reads the file.

## Sharing examples

Use fictional transactions and generic format names in issues, test files, and screenshots. Keep statements and institution mappings outside the checkout. Review all branches, tags, release attachments, and build logs for identifying details before publishing. A later edit leaves earlier commits readable.

## Storage and recovery

The SwiftUI app uses GRDB with SQLCipher to store `finance.sqlite` under `~/Library/Application Support/LocalFinanceApp/`. A random database key is stored in the macOS Keychain with a user-presence requirement. The current build runs without App Sandbox and stays unlocked until you quit it.

1. After unlocking, open **Security** and choose a backup password of at least 16 characters. Save the encrypted key file separately and retain the password.
2. Back up the database separately with the app closed, including any associated SQLite journal or WAL files. The key backup contains no transactions.
3. To recover a missing Keychain item, restore the database first. Choose **Recover database key** on the lock screen and select the corresponding backup. Recovery checks the key against the restored database and refuses to overwrite an existing Keychain item.

If you lose the original key and cannot decrypt a matching key backup, the database cannot be recovered. Keep original statements, databases, key backups, and private signing settings outside the repository.

## Tests

Run `swift test --build-system native` from the project root on macOS. The suite uses temporary databases, fictional CSV fixtures, and a mock analyst. It covers import validation, repeat imports, rollback, Inbox events, encrypted persistence, recovery key checks, backup tampering, and read-only queries.

Before a release candidate, run `bash scripts/verify-release.sh`. It fails if this Mac has no valid signing identity, builds the Release app with normal signing enabled, rejects ad hoc signatures, and verifies the resulting bundle with `codesign`. Keep the resulting app with `KEEP_BUILD_ARTIFACTS=1` and perform the printed Unlock/reject/relaunch check; macOS user-presence prompts require a person and cannot be meaningfully automated. For a distribution-signed artifact, add `VERIFY_GATEKEEPER=1` to run the Gatekeeper assessment.

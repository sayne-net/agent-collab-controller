# Dual-Session Collaboration Protocol

A lightweight, human-in-the-loop coordination protocol for pair-programming with two autonomous AI agents on a single working tree.

---

## The Core Concept

Most multi-agent frameworks run autonomous loops that quickly diverge, race each other, or lose alignment with the developer. 

**AI Collab Controller** solves this with three principles:
1. **Human Steering**: The human developer remains the Lead (`Human (Lead)`), defining objectives, alignment decisions, and approving phase transitions.
2. **Mutual Exclusion (The Implement Lock)**: Only **one** agent may hold the `implement` role at any time. The other agent is placed in `review`, `advise`, or `idle`. This completely eliminates concurrent file write conflicts.
3. **Ephemeral Scratchpad vs. Durable Memory**: Fast, scratch-pad coordination happens in a local, gitignored markdown file (`.ai/blackboard.md`). Permanent decisions and task tracking belong in GitHub Issues, commits, and project documentation.

---

## Flow Control States

| Flow State | Meaning |
|------------|---------|
| `🟢 GO` | Proceed with work in the currently assigned role. |
| `🟡 PAUSE` | Wait for human clarification or decision. Agents must not execute modifying actions. |
| `🔴 ALL STOP` | Immediate halt. Both agents must idle and cease work. |

> [!IMPORTANT]
> `🟢 GO` means continue in your **assigned** role. It is **never** a promotion to `implement`.

---

## Role Matrix

| Role | Permitted Actions | Forbidden Actions |
|------|-------------------|-------------------|
| `implement` | Edit repository files, run local commands, execute tests, draft documentation. | Dual-implementing when another agent is already implementing. |
| `review` | Read-only inspection, run verification tests, audit diffs. Append review notes to scratchpad. | Editing the implementer's active files or committing unreviewed code. |
| `advise` | Analyze questions, propose approaches, recommend decisions in scratchpad. | Editing tracked project files, committing to git, making external state changes. |
| `plan` | Outline architecture, risks, and milestones in scratchpad. | Implementing code before plan approval. |
| `inventory` | Read repository status, inspect environment, check logs. | Mutating project files. |
| `idle` | Passive state. Do not run tools. | Any file or system mutation. |

---

## Where the controller runs

Install the controller once (for example `$HOME/agent-collab-controller`). Launch it with `-TargetRepo` set to the project working tree. The last opened repo is stored in `$HOME/.blackboard/config.json`. Close Project git commands use that target. Updating the controller app uses the controller checkout. An in-repo copy of `blackboard-ui.ps1` that only forwards to this install stays a frozen shim.

## The Blackboard Lifecycle

### Phase Progression Ladder

Phases are status badges. They do not assign seat roles. **Auto Step** mode defaults to `Off`. When active, gated sign-offs advance the badge one step and leave the role dropdowns alone. The operator, or a workflow preset the operator selects, sets roles. Pitch still forces both seats to `advise`. At most one seat may be `implement`.

The phase combo is:

`ready` → `pitch` → `discuss` → `plan` → `implement` → `review` → `test` → `debrief`

`debrief` returns to `ready` when that badge advances or project close is confirmed. `plan`, `review`, and `debrief` are real badges, not aliases.

1. **Pitch**: Agents suggest options without touching code. Both seats are `advise`.
2. **Discuss** and **Plan**: Agents debate trade-offs and settle restore/renumber decisions before `implement` starts (**HUM15**). Never reuse an identifier (`[AG-n]`, `HUMn`, seat names); the only legal renumbering is restore-then-append with an explicit mapping on the board (**HUM23**). Consensus lines can promote to Alignment before exiting discuss.
3. **Implement**: Entering implement defaults both seats to `review`; Human Lead assigns the implementer. Exactly one agent writes code. The other reviews, advises, or idles. Every bug fix in implement notes must trace `symptom → root-cause (file:line) → failing-test` (**HUM18**). Commit changes locally with a descriptive message before `review` starts (**HUM17**).
4. **Review** and **Test**: Verification notes. Roles are not rewritten when the badge changes. Uncommitted changes at the start of `review` are a hard **stop condition** (**HUM16**). In `review`: (a) extract a clean checkout (`git archive HEAD | tar -x` into a temp directory) and run `pwsh .\scripts\blackboard-ui-test.ps1` there so dirty working-tree files cannot mask missing commits; (b) **matcher-audit checklist** (**HUM14**): name every matcher/identity helper touched or relied on, read it with the same rigor as its callers, and verify every dedupe/similarity heuristic ships with both a positive test and a negative test proving distinct items do not merge (**HUM24**). In `test`, implementer sign-off is gated on `pwsh .\scripts\blackboard-ui-test.ps1` printing `PASS`, and every sign-off/review note must quote the environment (OS, `pwsh` version, workstation vs clean checkout) alongside check counts. Any gate that cannot run in the current environment must be recorded explicitly as `N/A(reason=<env/cause>)` alongside `PASS`/`FAIL`/`SKIP` — never silently omitted or falsely claimed as passed (**HUM19**, **HUM26**). Every `-Verify`-style path must include a corrupt-the-input mutation test proving `-Verify` fails on drift. Alignment is edited row-by-row (via **Demote** or direct edit); an empty Alignment box refuses to overwrite a populated disk section.
5. **Debrief**: Post-run review with unbounded structured suggestions (Process, Work, Rules). Objective prompt text is strictly preserved until answers are written. AI seats may tick their own sign-off (`[x]`) immediately after writing complete debrief answers without waiting for the Human Lead; Human Lead sign-off (and any visible co-reviewer sign-offs) remains required before **Close Project**. Automated headless tests (`scripts/blackboard-ui-test.ps1`) run in an isolated process and do not require humans to update or relaunch an open client; use the non-blocking stale-script/Relaunch indicator for manual UI verification. Per-client human identity (`myHumanIds` in local `$HOME\.blackboard\config.json`, never in shared `.ai/clients.json` or `.ai/blackboard.md`) is a self-asserted convenience guard against accidental edits, not authentication or access control. "Complete" means committed and pushed (or explicitly deferred with the reason on the board), never "written locally" (**HUM25**). Before closing, run `pwsh .\scripts\smoke-live-smb-paste.ps1 -Smb -Paste` once against live targets and record its output on the board (or `N/A(reason=...)` if unreachable). Human Lead uses **Close Project** (after debrief completion) to audit the **target** repo, confirm tracked files, and optionally push. Secrets and `.ai/` are refused. Push waits until refused paths are gone. Snapshots stay in that repo's `.ai/history/`.

### Auto Step Modes & Sign-Off Advancement

Auto Step supports four modes via the header dropdown (`cbAutoStepMode`):
- `Off`: Auto-advance is disabled. Phase selection remains fully manual.
- `L1 (Lead)`: Advances the phase badge when Human (Lead) sign-off is checked.
- `L2 (Lead + Seat 1)`: Advances when Human Lead and Seat 1 (if active/gated) sign-offs are checked.
- `L3 (Lead + Both)`: Advances when Human Lead and both active/gated seats are checked.

Each phase uses the sign-off checkboxes (`Human`, `AI 1`, `AI 2`). A scratchpad counts as signed off only when the latest top-level note says `Sign-off: [x]`. Older `[x]` lines in that pad do not carry into the next phase.

When required sign-offs for the active Auto Step mode are complete while Flow Control is `🟢 GO`, the controller clears the checkboxes, saves them unchecked, and auto-advances one phase badge without changing roles.

Unchecking a box never moves backward. Auto-advance is blocked during `🟡 PAUSE` or `🔴 ALL STOP`.
Intermediate advances do not commit or push git; final shipping remains safely on the **Close Project** button.

### Kickoff Auto-Switch

The Kickoff panel includes an **⇄ Auto-Switch** checkbox (`chkAutoSwitchSeat`, default off). When enabled, successfully copying or sending a prompt to `Seat 1` automatically flips the target dropdown to `Seat 2`, and vice versa. When the target is set to `Both`, Auto-Switch remains inactive.

### Second-Human Prompt & Steering Proposals

Second humans (`human-2`..`human-4`) remain read-only on the Lead-owned Objective, Alignment, and Human Steering Notes editors. Their Lead-controlled access level is stored in the shared, gitignored `.ai/human-access.json`: `read`, `approval` (legacy missing-entry default), or `edit`. New join approvals write `read`. Only `approval` and `edit` may submit a **prompt** proposal (append to `Current Objective & Prompt`) or a **steering** proposal (append to `Human Steering Notes`) for Lead review. `edit` also enables direct editors for those two sections in the participant dialog; saves are lease-protected, compare the expected disk bodies, and refuse concurrent changes. Unknown access values fail closed to `read`. Access never grants Lead-only identity, approval, phase, Close Project, or update controls.

**Board navigation is available to every client state.** Browse, the recent-boards selector, and Use Fallback can switch the local view to another board (so a second human can open a board they own) even when the current identity is H2, unset, or stale. These handlers never save the current shared board for a non-Lead; unsaved local changes are discarded. Creating a new board or adopting a folder remains Lead-only.

Proposals live in the gitignored `.ai/human-proposals.json` sidecar alongside the board; the author is resolved from the board participant row, not supplied as free text.

Only the Human Lead's **Proposals (N)** button opens the review dialog. **Approve & add to board** appends the proposal text to the chosen existing section under the board lease and marks the proposal approved; **Deny** changes only the sidecar and leaves the board unchanged. A repeated approval is refused, and a pending proposal whose author has been removed cannot be approved. Pending proposals are capped at eight, resolved history retains the most recent twenty, and a proposal is limited to 8,000 characters. The local identity remains self-asserted; Lead review is the approval gate, not authentication.

**Relaunch** is available to the Lead and to human co-reviewers (not unset/stale identities). A non-Lead relaunch never saves shared board state; **Update App** remains Lead-only.

### Lead Lock and Board ID

New boards created as Lead get a random board ID and Lead key. Only a salted verifier is shared in the gitignored `.ai/lead-lock.json`; the key stays in local `$HOME\.blackboard\lead-keys.json`. On a locked board, claiming the Lead identity requires a matching local or entered key. Legacy boards without `.ai/lead-lock.json` keep the old unlocked behaviour; the Lead can explicitly run **Lock Lead role to this PC** to upgrade one. Missing or invalid lock metadata never hides the board: H2 access continues, while Lead claiming fails closed until the key is imported or the file is repaired. This is an accident guard on a writable shared folder, not authentication or a filesystem access-control boundary.

### Scratchpad Edits & Line Endings (HUM8)

Agents must only modify bytes under their own `### <Seat> Scratchpad` heading (plus their own `Sign-off (Complete)` cell when closing) and must preserve the file's existing line endings (`CRLF` vs `LF`). **Rendered-identical reformatting of untouched sections or EOL conversion across the file is still a violation.** Use `pwsh .\scripts\board-append.ps1 -Seat "<Seat>" -Text "..." -Verify` as the sanctioned way to append a scratchpad note.

### Serialization & UI Guard Rules (HUM28)

1. **Regex-consumer audit for serialized markers/tokens**: Whenever changing any serialized board marker, HTML comment token (for example `<!-- id:... -->`), or role-row format, grep and update **every** parser, writer, rewriter, and deleter regex in the same commit, and include both a round-trip test and a removal test.
2. **Inventory-driven positive allowlist for non-Lead guards**: Authorization and read-only UI states (`human`, `unset`, `stale`) must use one shared XAML-inventory-driven, default-deny positive allowlist consumed by both `Apply-ClientIdentityUiState` and automated tests — never a manual blacklist. Every new interactive control must be classified explicitly and defaults to disabled when unclassified.
3. **Local identity trust boundary**: `myHumanIds` in local `$HOME\.blackboard\config.json` is a self-asserted convenience guard against accidental edits, not authentication or access control. Cross-client identity/join UX changes require an isolated two-profile GUI check alongside headless tests.
4. **HUM4 ordered roadmap**: (1) conflict-safe per-section save/diff modal, (2) per-seat dispatch activity/stall indicator, (3) structured operator-readable run/event log.

### Pushback & Chat Brevity

1. **Constructive Pushback**: Agents are permitted to push back against the Lead when technical correctness or project safety is at stake. Put the full argument and justification into your scratchpad note first, then output at most one concise line in chat summarizing the pushback.
2. **Chat Brevity**: Chat responses must remain concise results only (status, key findings, or one-line pushback). All detailed proposals, tables, code snippets, and analysis belong in the blackboard scratchpad.

### Automated UI & Workflow Verification

Run the headless verification suite:
```powershell
pwsh .\scripts\blackboard-ui-test.ps1
```
This tests Alignment item code extraction, prompt roundtrips, F5 / Refresh disk reloading, DeepSeek profile integration, default phase role assignments, gate persistence, Implementation Scope roundtrip, Auto Step modes L1–L3, Kickoff Auto-Switch, and reconcile auto-transitions. Implementer sign-off is gated on this command printing `PASS`.

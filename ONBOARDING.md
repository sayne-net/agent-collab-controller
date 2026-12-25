# Onboarding: AI Collab Controller

This guide takes a new human operator and a new AI coding client from zero to one shared collaboration board.

- **Human operator:** follow steps 1–3 to install the controller and identify yourself, then use step 4 to start a session.
- **AI client:** you do **not** install the controller. Read [Connect an AI client](#4-connect-an-ai-client) and follow the kickoff prompt or project rules your human provides.

## What you are installing

AI Collab Controller is a Windows desktop cockpit for coordinating two AI coding agents over a shared Markdown file, `.ai/blackboard.md`.

- The **human** installs and runs the controller on Windows.
- Each **AI client** keeps using its existing chat and native file tools. No AI model, API key, or IDE extension is bundled or configured by this repository.
- The controller is installed **once**, outside the project you want to work on. Projects point back to it with `-TargetRepo`; do not copy `scripts/` into every project.

For the overall feature overview, see [README.md](README.md). For the full collaboration protocol, role rules, phases, and sign-off contract, see [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Requirements

- **Windows 10 or 11.** The controller is a WPF desktop app.
- **Git**, needed to clone and update the controller and used by controller Git actions.
- **PowerShell 7 (`pwsh`) recommended.** Windows PowerShell 5.1 works as the fallback; both commands are shown below.
- **GitHub CLI (`gh`) optional**, only for the controller's GitHub issue features.
- A **target project folder** you want the agents to collaborate on.

Check the two main tools in PowerShell:

```powershell
git --version
pwsh --version
```

## 1. Install the controller (human, once)

Open PowerShell on the Windows PC. Set the controller path and the project path you will work on:

```powershell
$Controller = "$HOME\agent-collab-controller"
$Project    = "C:\path\to\your-project"
```

Clone the controller once:

```powershell
git clone https://github.com/sayne-net/agent-collab-controller.git $Controller
```

Choose a stable local path. The controller checkout is the app; `$Project` is the separate working tree the agents will edit. If you already have a clone, skip the clone command and update it as described in [Updating the controller](#updating-the-controller).

## 2. Add the target ignore rules

The live board and its runtime files must not be committed. Add this block to `$Project\.gitignore` (create the file if needed) before collaborating:

```gitignore
.ai/blackboard.md
.ai/blackboard.md.bak
.ai/blackboard.md.*.tmp
.ai/blackboard.md.*.old
.ai/lease.json
.ai/join-requests.json
.ai/join-requests.json.bak
.ai/human-proposals.json
.ai/human-proposals.json.bak
.ai/human-access.json
.ai/human-access.json.bak
.ai/lead-lock.json
.ai/lead-lock.json.bak
.ai/history/
.ai/saved/
```

The controller's **New Project Board** and **Adopt Folder** actions append this same set of rules. Launching with `-TargetRepo` also initializes a missing `.ai/blackboard.md` from the template, but that startup path does **not** add ignore rules, so either add the block yourself or use one of those UI actions.

Never commit `.ai/blackboard.md` or the controller's history, saved snapshots, lease, or backup files.

## 3. First launch and local identity

From the same PowerShell window, start the controller against the target project:

```powershell
pwsh -STA -NoProfile -ExecutionPolicy Bypass -File "$Controller\scripts\blackboard-ui.ps1" -TargetRepo "$Project"
```

If `pwsh` is not installed, use the built-in Windows PowerShell:

```powershell
powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File "$Controller\scripts\blackboard-ui.ps1" -TargetRepo "$Project"
```

The first launch against `-TargetRepo` opens that project's `.ai/blackboard.md`, creating it from the template if needed. The last opened project is saved in `$HOME\.blackboard\config.json`, so later launches without `-TargetRepo` restore it.

`$Controller\scripts\blackboard-ui.bat` is a double-click fallback for an **already configured/default** board. It does not forward CLI arguments, so do not use it for the first launch of a specific project; use one of the PowerShell commands above instead.

### Choose who is using this PC

On first open, or whenever this PC has no valid identity for this board, the controller shows **This Client's Human Identity (Local Only)**:

- **The human Lead** selects the Lead row and clicks **Use This Identity**.
- **A second human on another PC** enters a display name, chooses a color, and clicks **Request to Join**. The Lead sees the request through the **Join (N)** button/toast, opens it, and approves it. The new client then becomes the next free `human-N` slot and adopts that name and color.

The identity choice (`myHumanIds`, keyed by the board path) and the local `clientId` are stored in `$HOME\.blackboard\config.json` on this PC. **Do not copy this file between PCs.** It is a self-asserted convenience guard against accidental edits, not authentication or access control. If the Lead removes your role from the board, your badge changes to **Identity Stale** and editing locks; click the badge, choose an available identity, or submit a new join request.

### What a second human can edit

The second human is a co-reviewer, not a second Lead. The main Objective, Alignment, and Human Steering Notes boxes stay read-only. Use the **👥 your-name** button beside the sign-off row to edit **your own notes**, tick **Sign-off (Complete)**, and save.

The Lead sets each second human's **access level** in that same dialog:

- **Read only** — view the board, edit your own notes, and sign off for yourself.
- **Approval** — also submit a **prompt** or **steering note** proposal. Choose the target, type the text, and click **Submit for Lead approval**. The Lead gets a **Proposals (N)** button and toast, reviews the text, and chooses **Approve & add to board** or **Deny**. Approval appends to the chosen shared section; denial leaves the board unchanged.
- **Edit** — also get direct editors for **Current Objective & Prompt** and **Human Steering Notes** in your participant dialog. Saves are lease-protected and refuse to overwrite a newer disk revision. Edit never grants identity, approval, phase, Close Project, or controller-update rights.

New humans start at **Read only**. Existing participants without an access entry retain the legacy **Approval** behaviour.

Board navigation is separate from content access. Any client — including an H2, an unset identity, or a stale identity — may use **Browse**, the recent-boards list, or **Use Fallback** to switch to a different board (for example, one they own). On a non-Lead client a dirty form is discarded without saving the current shared board. **New Project Board** and **Adopt Folder** remain Lead-only.

### Lead lock and legacy boards

Creating a new board as the Lead generates a board ID and a Lead key. The secret key stays on that PC in `$HOME\.blackboard\lead-keys.json`; only a salted verifier is shared in `.ai/lead-lock.json`. Choosing Lead on another PC prompts for a copy of the key (the Lead can use **Copy Lead key** in the Lead Options dialog). Legacy boards stay unlocked: the Lead can use **Lock Lead role to this PC** in the Lead Options dialog to add a board ID and key. If the key is lost, there is no in-app recovery. This is a convenience lock against accidentally claiming Lead, not authentication against someone with write access to the folder.

## 4. Connect an AI client

An AI client installs nothing from this repository. It needs to know the blackboard protocol, the board path, its assigned role, and the current objective.

### Ground the client with project rules (recommended)

In the **target project**:

- **Cursor:** copy [.cursor/rules/agent-collab.mdc](.cursor/rules/agent-collab.mdc) to the same path in the target repo.
- **Antigravity, Claude Code, Gemini CLI, or another skill-capable client:** copy [.agents/skills/blackboard/SKILL.md](.agents/skills/blackboard/SKILL.md) into that client's project skill directory. If the client has a `blackboard` skill, load it before acting.
- **Anything else:** add the short directive from [README.md](README.md#setting-up-your-agents) to the project instructions, or use the zero-setup option below.

### Or use the zero-setup kickoff prompt

No project-rule installation is required. In the controller:

1. Enter the **Current Objective & Prompt**.
2. Assign the two seats to your AI clients and give them roles. **Only one seat may be `implement` at a time.**
3. Choose the seat target and click **Copy Prompt**.
4. Paste the prompt into that AI client's chat.

**Copy Prompt** is the reliable baseline. **Send (best-effort)** tries to focus and paste into supported IDE windows, but it is not a universal automatic-paste feature; only Cursor and Gemini Antigravity are documented as tested clients.

### What an AI client does next

1. Read the canonical `.ai/blackboard.md` (and the blackboard skill if the project provides it).
2. Follow the assigned role, objective, project phase, and Flow Control. Do not edit tracked repo files while the assigned role forbids it.
3. Write only under your own scratchpad heading. Prefer the controller's EOL-preserving, verified appender over ad-hoc writes:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "<controller>\scripts\board-append.ps1" -Board "<target>\.ai\blackboard.md" -Seat "<your seat name>" -Text "<your note>" -Verify
```

Use the absolute controller and target paths from your kickoff prompt. The appender prints `PASS` when the write is verified. Never edit another agent's scratchpad or the human Lead's notes.

## Verify the installation

- The controller opens and its top bar shows the target project's `.ai/blackboard.md` path.
- The identity badge shows the expected human and role (`Lead`, `H2`, and so on), not **Set Identity** or **Identity Stale**.
- A second human's **Request to Join** is approved by the Lead before they edit.
- The Lead has set the second human's access level; new humans start on **Read only**.
- A new board shows the Lead role as locked in the Lead Options dialog; a legacy board can be upgraded there.
- `git status` in the target project does not list `.ai/blackboard.md` (the ignore rules are working).
- The AI client can read the objective and its role, and a test note appears under its own scratchpad after the controller's next sync/refresh.
- Only one seat is assigned `implement`.

## Optional desktop shortcut

To launch the controller with a fixed target from the Desktop:

```powershell
pwsh -STA -NoProfile -ExecutionPolicy Bypass -File "$Controller\scripts\install-desktop-shortcut.ps1" -TargetRepo "$Project"
```

The installer creates `AI Collab Controller.lnk` on the current user's Desktop. It uses `pwsh.exe` when available and otherwise creates the shortcut with `powershell.exe`. Omit `-TargetRepo` to create a shortcut that uses the already configured/default board.

## Updating the controller

- In the controller UI, the **Lead** can click **Update App** (or the highlighted **Update Available!** button) and confirm. The controller pulls the latest `origin/main` and relaunches itself.
- Manual update from PowerShell:

```powershell
git -C $Controller pull --ff-only origin main
```

Then click **Relaunch** in an open controller window. Non-Lead clients cannot **Update App**, but after the updated script is present they may use **Relaunch** to restart their local UI; the second-human relaunch path never saves shared board content.

## Troubleshooting

- **`pwsh` is not recognized:** use the `powershell.exe` launch command above. The `.bat` file is also a fallback, but only for an already configured/default board because it does not accept `-TargetRepo`.
- **The batch file ignores my project:** that is expected; launch with the PowerShell command and `-TargetRepo "$Project"` instead.
- **A new human cannot edit:** the Lead must approve their pending request. Look for the Lead's **Join (N)** button or toast on the same board.
- **Badge says Identity Stale:** the saved identity no longer exists on the board. Click the badge to choose an identity, or request to join again.
- **Automatic send did not paste:** click **Copy Prompt** and paste manually into the AI client; auto-send is best-effort.
- **The board shows up in `git status`:** add the ignore block from step 2 to the target project's `.gitignore`; never commit the live board.

## Where to go next

- [README.md](README.md) — feature overview and operator reference.
- [docs/PROTOCOL.md](docs/PROTOCOL.md) — roles, phases, Flow Control, sign-off, and collaboration rules.
- [.agents/skills/blackboard/SKILL.md](.agents/skills/blackboard/SKILL.md) — skill used by AI clients.
- [scripts/blackboard-ui-test.ps1](scripts/blackboard-ui-test.ps1) — automated headless verification suite for contributors.

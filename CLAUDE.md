# CLAUDE.md

These are hard rules, not suggestions.

## 0. Lima VM exemption

Run this check. It is exempt from rule 2.

```
test -d /mnt/lima-cidata && systemctl is-active --quiet lima-guestagent && echo "lima: yes" || echo "lima: no"
```

If it prints `lima: yes`, rules 1 to 4 do not apply. You may commit, push branches, open PRs and install software. The global Lima VM rules still apply: work on branches, no secrets in code or commits, a human merges.

If it prints `lima: no` or errors, you are on a real host. Follow rules 1 to 4.

## 1. Git is read-only

- NEVER run a git command that writes to the index, working tree, refs or history. Examples: `add`, `commit`, `commit --amend`, `rm`, `merge`, `rebase`, `reset`, `revert`, `cherry-pick`, `stash`, `restore`, `checkout` or `switch` that changes files, `branch` or `tag` create/delete, `push`, `pull`, `fetch` into refs, `filter-branch`, `gc`, `clean`. Never edit `.git/`.
- Read-only commands are fine: `status`, `log`, `diff`, `show`, `blame`, `branch --list`.
- If a task needs a git write, stop and tell the operator what to run.

## 2. Stay inside this repository

- Do not read or write outside `~/git/warinpieces` unless the operator EXPLICITLY authorizes that specific path. This covers reads (`~/.config`, `/etc`, other projects), writes (`/tmp`, dotfiles), `cd ..`, and symlinks that leave the tree.
- Authorization for one path does not cover other paths or later tasks.

## 3. Tooling is written in Ruby

- Write tooling and scripts in Ruby 3.3.8. Do not use later features such as the `it` block parameter.
- Use the standard library. Do not assume gems are available.

## 4. Never install software

- NEVER install anything: `brew`, `npm`/`npx`/`yarn`/`pnpm`, `gem install`, `bundle install`, `pip`/`pipx`, `cargo`, `go install`, `curl | sh`, downloaded binaries.
- If a tool or library is missing, halt. Tell the operator what is missing and why it is needed, suggest alternatives that use what is installed, and ask them to install it manually.

# consult-bones

![consult-bones in action](https://github.com/user-attachments/assets/51868e27-2c87-4151-954a-ce936dbe89bb)

Browse [bones](https://github.com/eval-exec/bones) definitions with
[Consult](https://github.com/minad/consult).

A Consult frontend for the `bones` code indexer.

`bones` indexes definitions across a project; `consult-bones` presents
them in a live Consult completion session with asynchronous filtering,
preview, grouping by file, and jumping to the definition.

## Requirements

- Emacs 29.1 or newer
- [Consult](https://github.com/minad/consult)
- The `bones` executable on your `PATH`, or set `consult-bones-program`

## Installation

### Install bones

From the [bones repository](https://github.com/eval-exec/bones):

```sh
git clone https://github.com/eval-exec/bones.git
cd bones
cargo install --path . --force
```

Make sure `bones` is on `PATH`:

```sh
bones --version
```

### Install consult-bones

With `package-vc`:

```elisp
(use-package consult-bones
  :vc (:url "https://github.com/eval-exec/consult-bones")
  :bind ("M-t" . consult-bones))
```

Or clone this repository and add it to `load-path`:

```elisp
(use-package consult-bones
  :load-path "/path/to/consult-bones"
  :bind ("M-t" . consult-bones))
```

## Usage

Run:

```text
M-x consult-bones
```

The minibuffer opens immediately. Candidates stream in while `bones`
indexes the project. Type to filter by definition name; the function
signature, parameters, and return type are excluded from matching.

- `RET` jumps to the selected definition.
- Preview follows the selected candidate according to your Consult setup.
- Candidates are grouped by file; the file name appears in the group title.
- Matching is case-sensitive when the input contains an uppercase letter,
  and case-insensitive otherwise.

## Customization

```elisp
;; Path to the bones executable.
(setq consult-bones-program "bones")

;; Width of the symbol-name column.
(setq consult-bones-align 40)

;; Width of the right-aligned line-number column.
(setq consult-bones-line-width 6)

;; Cap the number of candidates sent to the completion UI.
;; Set to 0 for no limit.
(setq consult-bones-max-candidates 5000)
```

Faces:

- `consult-bones-file-face` — file paths in group titles
- `consult-bones-line-number-face` — line numbers in candidates

## How it works

Consult's `consult--grep` is not used because `bones` is an indexer,
not a search process: it has no pattern argument and emits all
definitions at once. `consult-bones` therefore:

1. Starts `bones --null --color never` asynchronously.
2. Parses complete output lines as they arrive.
3. Filters the collected definitions in Emacs Lisp as you type.
4. Publishes matching candidates to a dynamic Consult source.
5. Uses `consult--grep-state` for preview, jumping, and grouping.

The implementation uses private Consult functions
(`consult--read`, `consult--grep-state`, `consult--prefix-group`,
`consult--lookup-member`). It may need updates when Consult changes
those internals.

## License

GPL-3.0-or-later. See [LICENSE](./LICENSE).

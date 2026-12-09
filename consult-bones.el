;;; consult-bones.el --- Browse bones definitions with Consult -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Eval Exec

;; Author: Eval Exec <execvy@gmail.com>
;; URL: https://github.com/eval-exec/consult-bones
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (consult "1.0"))
;; Keywords: tools, convenience

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `bones' is a code indexer.  This package presents its definitions in
;; a Consult completion session with live, asynchronous filtering,
;; preview, grouping by file, and jumping to the definition.
;;
;; The `bones' executable must be on PATH, or customized through
;; `consult-bones-program'.
;;
;; Usage:
;;
;;   M-x consult-bones
;;
;; or bind it:
;;
;;   (keymap-set global-map "M-t" #'consult-bones)

;;; Code:

(require 'cl-lib)
(require 'consult)


;; `bones' is an indexer, not a search tool: it has no pattern argument.
;; `consult--grep' is therefore the wrong abstraction, since it expects the
;; process to filter the candidates.  Use `consult--async-dynamic' instead:
;; collect the definitions once, then filter them in Elisp.  Matching uses
;; the definition head (visibility, kind, name, impl target) with the
;; function signature removed, so parameters and return types do not match.
;; `consult--read' keeps preview, jumping and grouping from
;; `consult--grep-state'.


(defgroup consult-bones nil
  "Browse bones definitions with Consult."
  :group 'consult
  :prefix "consult-bones-")

(defcustom consult-bones-program "bones"
  "Path to the bones executable."
  :type 'string
  :group 'consult-bones)

(defvar consult-bones-history nil)

(defface consult-bones-file-face
  '((t :foreground "#5FAFFF"))
  "Face used for the file path in `consult-bones' group titles.
Keep this distinct from `font-lock-function-name-face', which is used
for function keywords in the candidate rows."
  :group 'consult-bones)

(defface consult-bones-line-number-face
  '((t :foreground "gray50"))
  "Face used for line numbers in `consult-bones' candidates."
  :group 'consult-bones)

(defcustom consult-bones-align 40
  "Width of the symbol-name column in the candidate display.
The name is padded to this width after the line number.  Set to 0 to
leave names unpadded."
  :type 'natnum
  :group 'consult-bones)

(defcustom consult-bones-line-width 6
  "Width of the right-aligned line-number column."
  :type 'natnum
  :group 'consult-bones)

(defcustom consult-bones-max-candidates 5000
  "Maximum number of candidates sent to the completion UI.
Very broad inputs can match tens of thousands of definitions, and
completion filtering then blocks input.  Limiting the published
candidates keeps typing responsive; enter more characters to narrow
the matches.  Set to 0 for no limit."
  :type 'natnum
  :group 'consult-bones)

(defun consult-bones--collect (paths)
  "Return the output lines of `bones' for PATHS."
  (apply #'process-lines
         consult-bones-program "--null" "--color" "never"
         (or paths (list "."))))

(defconst consult-bones--icon-regexp
  "[-\U000F0000-\U000FFFFD]"
  "Private-use icon characters emitted by bones.")

(defun consult-bones--skip-space (string pos)
  "Return the position after whitespace in STRING starting at POS."
  (while (and (< pos (length string))
              (memq (aref string pos) '(?\s ?\t)))
    (setq pos (1+ pos)))
  pos)

(defun consult-bones--skip-parens (string pos)
  "Return the position after the balanced parentheses at POS, or nil."
  (when (and (< pos (length string)) (eq (aref string pos) 40))
    (let ((depth 0) (i pos) (n (length string)) (done nil))
      (while (and (< i n) (not done))
        (let ((c (aref string i)))
          (cond ((eq c 40) (setq depth (1+ depth)))
                ((eq c 41)
                 (setq depth (1- depth))
                 (when (= depth 0) (setq done t)))))
        (setq i (1+ i)))
      (and done i))))

(defun consult-bones--skip-angle (string pos)
  "Return the position after the balanced angle brackets at POS, or nil.
A `->' inside the brackets is not treated as a closing bracket."
  (when (and (< pos (length string)) (eq (aref string pos) 60))
    (let ((depth 0) (i pos) (n (length string)) (done nil))
      (while (and (< i n) (not done))
        (let ((c (aref string i)))
          (cond ((eq c 60) (setq depth (1+ depth)))
                ((and (eq c 45) (< (1+ i) n) (eq (aref string (1+ i)) 62))
                 (setq i (1+ i)))       ; skip "->"
                ((eq c 62)
                 (setq depth (1- depth))
                 (when (= depth 0) (setq done t)))))
        (setq i (1+ i)))
      (and done i))))

(defun consult-bones--strip-signature (string)
  "Return STRING with the last function's signature removed.
The definition head is kept, e.g. \"impl Foo for Bar  fn baz\";
generic parameters, the parameter list, the return type and any
`where' clause are dropped."
  (let ((case-fold-search nil)
        (start 0)
        name-end)
    (while (string-match
            "\\(?:\\bfn\\|\\bdef\\|\\bfunc\\)[ \t]+\\([[:alpha:]_][[:alnum:]_]*\\)"
            string start)
      (setq name-end (match-end 0)
            start name-end))
    (if (null name-end)
        string
      (let ((pos (consult-bones--skip-space string name-end)))
        (when (and (< pos (length string)) (eq (aref string pos) 60))
          (setq pos (or (consult-bones--skip-angle string pos) pos)))
        (setq pos (consult-bones--skip-space string pos))
        (if (and (< pos (length string)) (eq (aref string pos) 40)
                 (consult-bones--skip-parens string pos))
            (substring string 0 name-end)
          string)))))

(defun consult-bones--match-text (text)
  "Return the part of bones TEXT used for matching.
Icons are removed and the function signature is stripped; the rest of
the definition (visibility, kind, name, impl target) is kept."
  (consult-bones--strip-signature
   (string-trim (replace-regexp-in-string consult-bones--icon-regexp "" text))))

(defun consult-bones--key (text)
  "Return (KEY . START) for the main defined symbol in bones TEXT.

START is the position of KEY in TEXT, used to align the key in the
candidate list."
  (let ((case-fold-search nil))
    (or
     ;; Last fn/def/func; impl lines include their method.
     (let ((start 0) found)
       (while (string-match
               "\\(?:\\bfn\\|\\bdef\\|\\bfunc\\)[ \t]+\\([[:alpha:]_][[:alnum:]_]*\\)"
               text start)
         (setq found (cons (match-string 1 text) (match-beginning 1))
               start (match-end 0)))
       found)
     ;; macro_rules! name
     (when (string-match "\\bmacro_rules![ \t]*\\([[:alpha:]_][[:alnum:]_]*\\)" text)
       (cons (match-string 1 text) (match-beginning 1)))
     ;; struct / enum / trait / union / type / const / static / mod / class
     (when (string-match
            (concat "\\b\\(?:struct\\|enum\\|trait\\|union\\|type\\|const"
                    "\\|static\\|mod\\|class\\)[ \t]+"
                    "\\([[:alpha:]_][[:alnum:]_]*\\)")
            text)
       (cons (match-string 1 text) (match-beginning 1)))
     ;; impl Trait for Type -> Type; impl Type -> Type
     (when (string-match "\\bimpl\\b" text)
       (let ((pos (consult-bones--skip-space text (match-end 0))))
         (when (and (< pos (length text)) (eq (aref text pos) 60))
           (setq pos (or (consult-bones--skip-angle text pos) pos)))
         (setq pos (consult-bones--skip-space text pos))
         (cond
          ((string-match "\\bfor[ \t]+\\([[:alpha:]_][[:alnum:]_]*\\)" text pos)
           (cons (match-string 1 text) (match-beginning 1)))
          ((string-match "\\([[:alpha:]_][[:alnum:]_]*\\)" text pos)
           (cons (match-string 1 text) (match-beginning 1))))))
     ;; C-like definition without a keyword: the identifier before "(".
     (when (string-match "\\([[:alpha:]_][[:alnum:]_]*\\)[ \t]*(" text)
       (cons (match-string 1 text) (match-beginning 1))))))

(defun consult-bones--key-face (text)
  "Return the face for the symbol name defined in bones TEXT."
  (let ((s (downcase text)))
    (cond
     ((string-match-p "\\(?:fn\\|def\\|func\\)[ \t]" s)
      'font-lock-function-name-face)
     ((string-match-p
       "\\b\\(?:struct\\|enum\\|trait\\|union\\|class\\|type\\|impl\\)\\b" s)
      'font-lock-type-face)
     ((string-match-p "\\b\\(?:const\\|static\\)\\b" s)
      'font-lock-constant-face)
     ((string-match-p "\\bmod\\b" s)
      'font-lock-keyword-face)
     ((string-match-p "\\bmacro_rules!\\b" s)
      'font-lock-preprocessor-face)
     (t 'font-lock-function-name-face))))

(defun consult-bones--parse (line)
  "Parse a bones output LINE into a plist.

The plist contains :file, :line, :text, :match-text, :match-down,
:key, :key-start and :key-face.  :match-text is the plain definition
head used for case-sensitive filtering, and :match-down is its
downcased form used for case-insensitive filtering."
  (let ((plain (substring-no-properties line)))
    (when (string-match "\\`\\([^\0]+\\)\0\\([0-9]+\\):\\(.*\\)\\'" plain)
      (let* ((file (match-string 1 plain))
             (line-number (string-to-number (match-string 2 plain)))
             (text (match-string 3 plain))
             (key (consult-bones--key text))
             (match-text (consult-bones--match-text text)))
        (list :file file
              :line line-number
              :text text
              :match-text match-text
              :match-down (downcase match-text)
              :key (car key)
              :key-start (cdr key)
              :key-face (consult-bones--key-face text))))))

(defun consult-bones--truncate-right (string width)
  "Truncate STRING to WIDTH, adding an ellipsis at the end."
  (if (<= (length string) width)
      string
    (concat (substring string 0 (max 0 (1- width))) "…")))

(defun consult-bones--format (record key-width line-width)
  "Format RECORD for grouping by file.

The candidate is \"file:LINE:KEY  definition\".  The
`consult--group' property makes `consult--prefix-group' strip the
file prefix when Vertico renders the group, so the file name appears
only in the group title.  The line number is right-aligned and the
symbol name padded to KEY-WIDTH."
  (let* ((file (plist-get record :file))
         (line-field (format (format "%%%dd" line-width)
                             (plist-get record :line)))
         (key-field (if (> key-width 0)
                        (format (format "%%-%ds" key-width)
                                (consult-bones--truncate-right
                                 (or (plist-get record :key) "") key-width))
                      (or (plist-get record :key) "")))
         (text (plist-get record :text))
         (cand (concat file ":" line-field ":" key-field "  " text))
         (file-len (length file))
         (line-start (1+ file-len))
         (line-end (+ line-start (length line-field)))
         (key-start (1+ line-end))
         (key-end (+ key-start (length key-field))))
    ;; Keep the underlying candidate in grep format: consult--grep-state
    ;; parses the file/line from these face properties for preview/jump.
    ;; Consult stores the group key in `consult--group'; older versions
    ;; used a property named `consult--prefix-group', so set both.
    (add-text-properties 0 file-len
                         `(face consult-bones-file-face
                                consult--group ,file
                                consult--prefix-group ,file)
                         cand)
    (put-text-property line-start line-end 'face
                       'consult-bones-line-number-face cand)
    (when (> (length key-field) 0)
      (put-text-property key-start key-end 'face
                         (or (plist-get record :key-face)
                             'font-lock-function-name-face)
                         cand))
    cand))

(defun consult-bones--filter (records input)
  "Keep RECORDS whose definition head matches INPUT.

Matching is case-sensitive when INPUT contains an uppercase letter,
case-insensitive otherwise (fzf smart-case).  Function signatures
(parameters, return types, `where' clauses), icons, file names and
line numbers are excluded from the match."
  (if (string-empty-p input)
      records
    (let* ((terms (split-string input "[ \t]+" t))
           ;; Bind `case-fold-search' to nil while detecting uppercase:
           ;; otherwise `[[:upper:]]' also matches lowercase letters and
           ;; every search becomes case-sensitive.
           (case-fold (let ((case-fold-search nil))
                        (not (string-match-p "[[:upper:]]" input))))
           ;; `string-search' is case-sensitive, so for case-insensitive
           ;; matching search the precomputed downcased definition head.
           (needles (if case-fold (mapcar #'downcase terms) terms))
           (key (if case-fold :match-down :match-text)))
      (cond
       ((null needles) records)
       ;; Fast path for the usual single-term query: avoid a second
       ;; closure and the `cl-every' call for every record.
       ((null (cdr needles))
        (let ((needle (car needles)))
          (seq-filter
           (lambda (record)
             (let ((text (plist-get record key)))
               (and text (string-search needle text))))
           records)))
       (t
        (seq-filter
         (lambda (record)
           (let ((text (plist-get record key)))
             (and text
                  (cl-every (lambda (needle)
                              (string-search needle text))
                            needles))))
         records))))))

(defun consult-bones--prepare (record)
  "Add the formatted candidate to RECORD."
  (when record
    (plist-put record :candidate
               (consult-bones--format
                record
                (if (> consult-bones-align 0) consult-bones-align 0)
                consult-bones-line-width))))

(defun consult-bones--records (paths)
  "Collect and prepare bones records for PATHS synchronously."
  (delq nil
        (mapcar (lambda (line)
                  (consult-bones--prepare (consult-bones--parse line)))
                (consult-bones--collect paths))))

(cl-defstruct (consult-bones--state (:constructor consult-bones--state-make))
  process records tail partial sink input active timer)

(defun consult-bones--start (paths)
  "Start `bones' for PATHS asynchronously and return its state."
  (let* ((state (consult-bones--state-make :input "" :active nil))
         (command (append (list consult-bones-program "--null" "--color" "never")
                          (or paths (list "."))))
         (process (make-process
                   :name "consult-bones"
                   :buffer nil
                   :command command
                   :coding 'utf-8-unix
                   :connection-type 'pipe
                   :noquery t
                   :filter (lambda (_process chunk)
                             (consult-bones--process-filter state chunk))
                   :sentinel (lambda (_process event)
                               (consult-bones--sentinel state event)))))
    (setf (consult-bones--state-process state) process)
    state))

(defun consult-bones--add-records (state records)
  "Append RECORDS to STATE, preserving bones order."
  (when records
    (if-let* ((tail (consult-bones--state-tail state)))
        (progn
          (setcdr tail records)
          (setf (consult-bones--state-tail state) (last records)))
      (setf (consult-bones--state-records state) records
            (consult-bones--state-tail state) (last records)))))

(defun consult-bones--process-filter (state chunk)
  "Parse CHUNK from bones and append complete records to STATE.
Only complete lines (terminated by a newline) are consumed; the rest
stays in STATE until the next chunk or process exit."
  (let* ((text (concat (or (consult-bones--state-partial state) "") chunk))
         (pos 0)
         (lines nil))
    (while (string-match "\n" text pos)
      (push (substring text pos (match-beginning 0)) lines)
      (setq pos (match-end 0)))
    (setf (consult-bones--state-partial state) (substring text pos))
    (let ((records (delq nil
                         (mapcar (lambda (line)
                                   (consult-bones--prepare
                                    (consult-bones--parse line)))
                                 (nreverse lines)))))
      (when records
        (consult-bones--add-records state records)
        (consult-bones--schedule-refresh state)))))

(defun consult-bones--sentinel (state event)
  "Handle bones process termination EVENT."
  (when (string-match-p "finished\\|exited" event)
    (let ((partial (consult-bones--state-partial state)))
      (when (and partial (not (string-empty-p partial)))
        (setf (consult-bones--state-partial state) "")
        (when-let* ((record (consult-bones--prepare
                            (consult-bones--parse partial))))
          (consult-bones--add-records state (list record))))))
  (unless (string-match-p "finished\\|exited\\|killed" event)
    (message "consult-bones: %s" (string-trim event)))
  (setf (consult-bones--state-process state) nil)
  (consult-bones--publish state))

(defun consult-bones--schedule-refresh (state)
  "Schedule a debounced candidate refresh for STATE.
Do not publish more often than `consult-async-refresh-delay'; the
completion UI coalesces refreshes anyway, so extra publications only
spend time filtering."
  (unless (consult-bones--state-timer state)
    (setf (consult-bones--state-timer state)
          (run-at-time
           (max 0.1 consult-async-refresh-delay) nil
           (lambda ()
             (setf (consult-bones--state-timer state) nil)
             (consult-bones--publish state))))))

(defun consult-bones--publish (state)
  "Push the candidates matching the current input to STATE's sink."
  (when (and (consult-bones--state-active state)
             (consult-bones--state-sink state))
    (let* ((input (or (consult-bones--state-input state) ""))
           (sink (consult-bones--state-sink state))
           (matches (consult-bones--filter
                     (consult-bones--state-records state) input))
           (visible (if (> consult-bones-max-candidates 0)
                        (seq-take matches consult-bones-max-candidates)
                      matches))
           (candidates
            (mapcar (lambda (record) (plist-get record :candidate))
                    visible)))
      (funcall sink 'flush)
      (when candidates
        (funcall sink candidates))
      ;; Do not force `sink' `refresh' here: `consult--async-refresh'
      ;; already coalesces refreshes after its delay, and forcing one
      ;; per keystroke/process chunk blocks the minibuffer.
      )))

(defun consult-bones--source (state)
  "Return the asynchronous source function for STATE."
  (lambda (sink)
    (setf (consult-bones--state-sink state) sink
          (consult-bones--state-active state) t)
    (lambda (action)
      (cond
       ((eq action 'setup)
        (funcall sink action))
       ((memq action '(destroy cancel))
        (setf (consult-bones--state-active state) nil)
        (consult-bones--stop state)
        (funcall sink action))
       ((stringp action)
        (setf (consult-bones--state-input state) action)
        (consult-bones--publish state))
       ((eq action 'refresh)
        (consult-bones--publish state))
       (t
        (funcall sink action))))))

(defun consult-bones--stop (state)
  "Stop bones and its refresh timer for STATE."
  (when (timerp (consult-bones--state-timer state))
    (cancel-timer (consult-bones--state-timer state))
    (setf (consult-bones--state-timer state) nil))
  (when-let* ((process (consult-bones--state-process state)))
    (when (process-live-p process)
      (delete-process process))
    (setf (consult-bones--state-process state) nil)))

;;;###autoload
(defun consult-bones (&optional dir initial)
  "Browse definitions produced by `bones' in DIR, filtering INITIAL input.
Only the definition head is matched, not file names or line numbers.
bones runs asynchronously; the minibuffer opens immediately and
candidates appear while definitions stream in.  At most
`consult-bones-max-candidates' matches are published to keep broad
queries responsive.
See `consult-grep' for the meaning of DIR and INITIAL."
  (interactive "P")
  (pcase-let* ((`(,prompt ,paths ,dir) (consult--directory-prompt "Bones" dir))
               (default-directory dir)
               (state (consult-bones--start paths)))
    (unwind-protect
        (consult--read
         (consult-bones--source state)
         :prompt prompt
         :state (consult--grep-state)
         :lookup #'consult--lookup-member
         :initial initial
         :require-match t
         :category 'consult-grep
         :group #'consult--prefix-group
         :history '(:input consult-bones-history)
         :add-history (thing-at-point 'symbol)
         :sort nil)
      (consult-bones--stop state))))

(provide 'consult-bones)
;;; consult-bones.el ends here

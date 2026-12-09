;;; mbork-human-review.el --- The human-review workflow  -*- lexical-binding: t; -*-

;;; Commentary:

;; Bookkeeping for the human-review workflow: asking questions (from the
;; review file or from a source buffer), walking the reading order and the
;; test plan, linting the file and checking it before archiving.  Threads,
;; entries, the hand-off (/ping-pong) and the menu on C-c r come from
;; `mbork-discussion'; this file registers its checks and menu columns there.
;; Part of the mbork-threads skill; load it through mbork-threads.el.
;;
;; Nothing here stages, commits or sets CLOSED on its own initiative.

;;; Code:

(require 'org)
(require 'subr-x)
(require 'cl-lib)
(eval-and-compile
  (add-to-list 'load-path (file-name-directory
                           (or load-file-name byte-compile-current-file
                               buffer-file-name))))
(require 'mbork-discussion)

(defgroup mbork-human-review nil
  "The human-review workflow of the mbork-threads skill."
  :group 'org)

(defcustom mbork-human-review-max-subject-length 69
  "Longest commit subject `mbork-human-review-copy-commit-message' copies quietly.
A longer one is still copied, with a ding and a warning.  nil: no check."
  :type '(choice (integer :tag "Characters") (const :tag "No check" nil)))

(defvar mbork-human-review--current-item nil
  "Marker of the item or step last opened by `mbork-human-review-next'.")

;;;; Locating things

(defconst mbork-human-review-live-name "human-review.org"
  "The live review file's name, in the directory of the archived ones.")

(defun mbork-human-review--relative-file ()
  "The live review file, relative to the repository root.
It sits among the archives, so that archiving it is a rename in place,
which changes none of its relative links."
  (concat (file-name-as-directory mbork-discussion-private-dir)
          "human-reviews/" mbork-human-review-live-name))

(defun mbork-human-review-file ()
  "Absolute path of the live review file, found from `default-directory'."
  (let* ((relative (mbork-human-review--relative-file))
         (root (locate-dominating-file default-directory relative)))
    (unless root
      (user-error "No %s above %s" relative default-directory))
    (expand-file-name relative root)))

(defun mbork-human-review--buffer ()
  "The buffer visiting the live review file, visiting it if needed."
  (find-file-noselect (mbork-human-review-file)))

(defun mbork-human-review--file-exists-p ()
  "Non-nil when a live review file exists above `default-directory'."
  (ignore-errors (mbork-human-review-file)))

;;;###autoload
(defun mbork-human-review-visit ()
  "Visit the live review file in the selected window."
  (interactive)
  (pop-to-buffer-same-window (mbork-human-review--buffer)))

(defun mbork-human-review--in-review-buffer-p ()
  (and buffer-file-name
       (equal buffer-file-name (ignore-errors (mbork-human-review-file)))))

(defun mbork-human-review--require-review-buffer ()
  (unless (mbork-human-review--in-review-buffer-p)
    (user-error "Not in %s" (mbork-human-review--relative-file))))

(defun mbork-human-review--context ()
  "Where point is: (item . MARKER), (step . MARKER), (threads . MARKER),
(checks . MARKER) or nil.
An item is a level-2 headline under `Reading order', a step one under
`Test plan', and point anywhere in its subtree, threads included,
counts as being in it.  `threads' is the general-discussion section,
`checks' the `Checks' section."
  (save-excursion
    (when (ignore-errors (org-back-to-heading t) t)
      (let (item)
        (while (> (org-current-level) 1)
          (when (= (org-current-level) 2)
            (setq item (point-marker)))
          (org-up-heading-safe))
        (let ((title (org-get-heading t t t t)))
          (cond ((equal title "Reading order") (and item (cons 'item item)))
                ((equal title "Test plan") (and item (cons 'step item)))
                ((mbork-discussion--general-section-p title)
                 (cons 'threads (point-marker)))
                ((equal title "Checks") (cons 'checks (point-marker)))))))))

(defun mbork-human-review--level-2 (kind keyword)
  "Markers of all level-2 headlines of context KIND, in KEYWORD if non-nil."
  (mbork-discussion--map-headlines
   (lambda ()
     (and (= (org-current-level) 2)
          (or (null keyword) (equal (org-get-todo-state) keyword))
          (eq (car (mbork-human-review--context)) kind)))))

(defun mbork-human-review--items (&optional keyword)
  "Markers of all reading-order items, only those in KEYWORD if non-nil."
  (mbork-human-review--level-2 'item keyword))

(defun mbork-human-review--steps (&optional keyword)
  "Markers of all test-plan steps, only those in KEYWORD if non-nil."
  (mbork-human-review--level-2 'step keyword))

;;;; Items: links and scopes

(defun mbork-human-review--ranges-in (string)
  "Line ranges written as (N) or (N-M) in STRING, as a list of (FROM . TO)."
  (let ((start 0) acc)
    (while (string-match "(\\([0-9]+\\)\\(?:-\\([0-9]+\\)\\)?)" string start)
      (let ((from (string-to-number (match-string 1 string))))
        (push (cons from (if (match-string 2 string)
                             (string-to-number (match-string 2 string))
                           from))
              acc))
      (setq start (match-end 0)))
    (nreverse acc)))

(defun mbork-human-review--item-ranges (item)
  "Line ranges named in ITEM's body, as a list of (FROM . TO)."
  (org-with-point-at item
    (mbork-human-review--ranges-in (mbork-discussion--body))))

(defun mbork-human-review--item-covering (file line)
  "The first reading-order item whose link is FILE and whose ranges hold LINE.
A guess: a Scope line may name ranges in other files too, so callers let
the user confirm or override it."
  (seq-find (lambda (item)
              (and (equal (mbork-discussion--link-file
                           (mbork-discussion--first-link item))
                          (expand-file-name file))
                   (seq-some (lambda (r) (<= (car r) line (cdr r)))
                             (mbork-human-review--item-ranges item))))
            (mbork-human-review--items)))

(defun mbork-human-review--item-scope-at (item)
  "ITEM's Scope as (POSITION . TEXT), or nil.
The Scope continues onto the next line while a line ends in a comma or
semicolon, or no range has appeared yet."
  (org-with-point-at item
    (let ((end (mbork-discussion--body-end)))
      (forward-line 1)
      (when (re-search-forward "^[ \t]*Scope:" end t)
        (let ((start (match-beginning 0)) acc)
          (beginning-of-line)
          (while (and (< (point) end) (< (length acc) 8)
                      (let ((line (string-trim
                                   (buffer-substring-no-properties
                                    (point) (line-end-position)))))
                        (push line acc)
                        (forward-line 1)
                        (or (string-match-p "[,;]\\'" line)
                            (not (string-match-p "([0-9]" (string-join acc " ")))))))
          (cons start (string-join (nreverse acc) " ")))))))

(defun mbork-human-review--item-scope (item)
  "The Scope: text of ITEM, or nil."
  (cdr (mbork-human-review--item-scope-at item)))

;;;; Choosing where a thread goes

(defun mbork-human-review--numbered (prefix markers)
  "MARKERS as (NAME . MARKER), named PREFIX, a running number and the headline."
  (seq-map-indexed
   (lambda (marker i)
     (cons (format "%s%d. %s" prefix (1+ i)
                   (mbork-discussion--headline-text marker))
           marker))
   markers))

(defun mbork-human-review--choose-parent (default)
  "Prompt for a thread's parent: an item, a step or the general discussion.
Return its marker; choosing the general-discussion section inserts it
when the file has none.  DEFAULT is a marker preselected in the prompt,
or nil for the general discussion.  Steps are numbered T1, T2, ..."
  (let* ((general (concat "* " mbork-discussion-general-section))
         (checks (mbork-discussion--section "Checks"))
         (choices (append (list (cons general nil))
                          (and checks (list (cons "* Checks" checks)))
                          (mbork-human-review--numbered
                           "" (mbork-human-review--items))
                          (mbork-human-review--numbered
                           "T" (mbork-human-review--steps))))
         (default-name (car (or (and default
                                     (seq-find (lambda (c)
                                                 (and (cdr c) (= (cdr c) default)))
                                               choices))
                                (car choices))))
         (name (completing-read (format "Thread goes under (default %s): "
                                        default-name)
                                (mapcar #'car choices) nil t nil nil
                                default-name)))
    (or (cdr (assoc name choices))
        (mbork-discussion--ensure-general-section))))

;;;; Commands: threads

;;;###autoload
(defun mbork-human-review-ask (&optional in-threads)
  "Start a TO-CLAUDE thread where point is, prompting for its title.
Inside a reading-order item, a test-plan step or `Checks', put it
there; under any other headline, under that headline.  In the
general-discussion section, or with prefix argument IN-THREADS, put it
there (inserting the section if needed) with a prompted link.  Before
the first headline, ask where."
  (interactive "P")
  (mbork-human-review--require-review-buffer)
  (let* ((context (mbork-human-review--context))
         (parent (cond (in-threads (mbork-discussion--ensure-general-section))
                       (context (cdr context))
                       ((ignore-errors (mbork-discussion--ask-parent)))
                       (t (mbork-human-review--choose-parent nil))))
         (under-threads (equal parent (mbork-discussion--general-section)))
         (title (read-string "Question title: "))
         (link (and under-threads
                    (mbork-discussion--read-link (mbork-human-review-file)))))
    (mbork-discussion--insert-thread parent title link)))

;;;###autoload
(defun mbork-human-review-ask-here ()
  "From a source buffer, start a TO-CLAUDE thread about point.
Prompt for where it goes, defaulting to the item whose Scope covers point.
In the general discussion it gets a link to point; under an item it
inherits the item's link."
  (interactive)
  (unless buffer-file-name
    (user-error "Not visiting a file"))
  (when (mbork-human-review--in-review-buffer-p)
    (user-error "In the review file itself -- use `mbork-human-review-ask'"))
  (let* ((link (mbork-discussion--make-link
                buffer-file-name (mbork-discussion--search-string)
                (mbork-human-review-file)))
         (file buffer-file-name)
         (line (line-number-at-pos))
         (review (mbork-human-review--buffer)))
    (deactivate-mark)
    (with-current-buffer review
      (let* ((parent (mbork-human-review--choose-parent
                      (mbork-human-review--item-covering file line)))
             (under-threads (equal parent (mbork-discussion--general-section)))
             (title (read-string "Question title: ")))
        (pop-to-buffer review)
        (mbork-discussion--insert-thread parent title
                                         (and under-threads link))))))

;;;; Commands: reading

(defun mbork-human-review--open-item (item)
  "Show ITEM, open its link in another window and echo its Scope.
ITEM may be a test-plan step, which usually has neither."
  (setq mbork-human-review--current-item item)
  (goto-char item)
  (org-fold-show-context 'link-search)
  (org-fold-show-entry)
  (let ((link (mbork-discussion--first-link item))
        (scope (mbork-human-review--item-scope item)))
    (when link
      (org-link-open-from-string (concat "[[" link "]]")))
    (message "%s%s" (mbork-discussion--headline-text item)
             (if scope (concat " -- " scope) ""))))

(defun mbork-human-review--goto-next (arg backward &optional from)
  "Move to the next unread answer, reading-order item or test step from FROM.
Steps come only once no item is left in TODO: testing follows reading.
ARG is the raw prefix: one C-u restricts to items and steps, two to threads."
  (let* ((review (mbork-human-review--buffer))
         (items-only (equal arg '(4)))
         (threads-only (equal arg '(16))))
    (pop-to-buffer review)
    (let* ((from (or from (point)))
           (thread (and (not items-only)
                        (mbork-discussion--pick
                         (mbork-discussion--threads "TO-MBORK") from backward)))
           (item (and (not threads-only) (not thread)
                      (mbork-discussion--pick
                       (or (mbork-human-review--items "TODO")
                           (mbork-human-review--steps "TODO"))
                       from backward))))
      (cond (thread (mbork-discussion--open-thread thread))
            (item (mbork-human-review--open-item item))
            (t (message "Nothing left: no TO-MBORK threads, no TODO items or steps"))))))

;;;###autoload
(defun mbork-human-review-next (&optional arg)
  "Go to the next unread answer (TO-MBORK), else the next TODO item or step.
Steps come once every item is DONE.  An item's link opens in another
window.  With one \\[universal-argument], items and steps only; with two,
threads only."
  (interactive "P")
  (mbork-human-review--goto-next arg nil))

;;;###autoload
(defun mbork-human-review-prev (&optional arg)
  "Like `mbork-human-review-next', backwards."
  (interactive "P")
  (mbork-human-review--goto-next arg t))

(defun mbork-human-review--item-for-source ()
  "The item the current source buffer is being read for.
The item last opened, when its link is this file; else the item whose
Scope covers point; else prompt."
  (let ((file buffer-file-name)
        (line (line-number-at-pos))
        (current mbork-human-review--current-item))
    (with-current-buffer (mbork-human-review--buffer)
      (cond ((and current (marker-buffer current)
                  (equal (mbork-discussion--link-file
                          (mbork-discussion--first-link current))
                         file))
             current)
            ((mbork-human-review--item-covering file line))
            (t (let ((parent (mbork-human-review--choose-parent nil)))
                 (unless (eq (car (org-with-point-at parent
                                    (mbork-human-review--context)))
                             'item)
                   (user-error "Not a reading-order item"))
                 parent))))))

;;;###autoload
(defun mbork-human-review-done ()
  "Mark the current item or step DONE and open the next TODO one.
In the review file, it is the one at point; in a source buffer, see
`mbork-human-review--item-for-source'.  Stages nothing."
  (interactive)
  (let ((item (if (mbork-human-review--in-review-buffer-p)
                  (let ((context (mbork-human-review--context)))
                    (unless (memq (car context) '(item step))
                      (user-error "Not inside a reading-order item or test step"))
                    (cdr context))
                (mbork-human-review--item-for-source))))
    (mbork-discussion--set-keyword item "DONE")
    (message "DONE: %s" (mbork-discussion--headline-text item))
    (mbork-human-review--goto-next '(4) nil (marker-position item))))

;;;; Findings: lint and archiving state

(defun mbork-human-review--collect (file check)
  "Run CHECK in a buffer visiting FILE; return its findings, sorted by line."
  (when (and (string-match-p "/human-reviews/" (expand-file-name file))
             (not (equal (file-name-nondirectory file) mbork-human-review-live-name)))
    (user-error "%s is an archived review, a record: not checked" file))
  (mbork-discussion--collect file check))

;;;; Lint

(defun mbork-human-review--scope-needle (name)
  "What to look for in the source for a Scope NAME like ~Foo.bar~ or ~f()~."
  (car (last (split-string (string-remove-suffix "()" name) "\\." t))))

(defun mbork-human-review--lint-scope-names (item pos scope)
  "Warn when a name in SCOPE is missing from the ranges it sits next to.
SCOPE is split on semicolons; each part's ~names~ must occur within that
part's ranges in ITEM's link file.  A warning only: a Scope may name
things in other files."
  (let ((file (mbork-discussion--link-file
               (mbork-discussion--first-link item))))
    (when (and file (file-readable-p file))
      (let ((lines (mbork-discussion--file-lines file)))
        (dolist (part (split-string scope ";"))
          (let ((ranges (mbork-human-review--ranges-in part))
                (start 0) names)
            (while (string-match "~\\([^~\n]+\\)~" part start)
              (push (match-string 1 part) names)
              (setq start (match-end 0)))
            (dolist (range ranges)
              (when (> (cdr range) (length lines))
                (mbork-discussion--report pos 'warning "range %d-%d is past the end of %s"
                                          (car range) (cdr range)
                                          (file-name-nondirectory file))))
            (dolist (name (and ranges (nreverse names)))
              (let ((needle (mbork-human-review--scope-needle name)))
                (unless (seq-some
                         (lambda (range)
                           (cl-loop for i from (1- (car range))
                                    below (min (cdr range) (length lines))
                                    thereis (string-search needle (aref lines i))))
                         ranges)
                  (mbork-discussion--report
                   pos 'warning "Scope: ~%s~ not within %s of %s -- rotted range?"
                   name
                   (mapconcat (lambda (r) (format "%d-%d" (car r) (cdr r)))
                              ranges ", ")
                   (file-name-nondirectory file)))))))))))

(defun mbork-human-review--lint-items ()
  "Every reading-order item has a link and a Scope with a line range.
A range's dash must be the ASCII hyphen-minus, not an en or em dash."
  (dolist (item (mbork-human-review--items))
    (unless (mbork-discussion--first-link item)
      (mbork-discussion--report item 'error "item has no link"))
    (let ((scope (mbork-human-review--item-scope-at item)))
      (cond ((null scope)
             (mbork-discussion--report item 'error "item has no Scope: line"))
            ((string-match-p "[0-9][ \t]*[\u2013\u2014\u2012][ \t]*[0-9]" (cdr scope))
             (mbork-discussion--report (car scope) 'error
                                       "Scope: a range with an en or em dash; use -"))
            ((null (mbork-human-review--ranges-in (cdr scope)))
             (mbork-discussion--report (car scope) 'error "Scope: has no line range"))
            (t (mbork-human-review--lint-scope-names item (car scope)
                                                     (cdr scope)))))))

(defun mbork-human-review--git-lines (&rest args)
  "The lines git prints for ARGS, run in `default-directory'; nil on failure."
  (let ((out (apply #'mbork-human-review--git args)))
    (and out (split-string out "\n" t))))

(defun mbork-human-review--target ()
  "The reviewed range from a `Target: ~...~' header line, or nil.
A range A..B as written; a single commit C as C^!, git's range for it."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "^Target: *~\\([^~\n]+\\)~" nil t)
      (let ((target (string-trim (match-string-no-properties 1))))
        (if (string-search ".." target) target (concat target "^!"))))))

(defun mbork-human-review--changed-files (root &optional target)
  "The files of the change under review in the repository at ROOT, absolute.
With TARGET, a git range, the files it changes; else the current change:
staged, unstaged and untracked.  Outside the private directory, existing
ones only (a deleted file has nothing to link to)."
  (let* ((default-directory root)
         (pathspec (list "--" ":(top)"
                         (format ":(top,exclude,glob)**/%s/**"
                                 mbork-discussion-private-dir)))
         ;; TARGET is text from the review file: never let git read it as
         ;; an option.
         (tracked (if target
                      (apply #'mbork-human-review--git-lines
                             "diff" "--name-only" "--end-of-options" target
                             pathspec)
                    (or (apply #'mbork-human-review--git-lines
                               "diff" "--name-only" "HEAD" pathspec)
                        (apply #'mbork-human-review--git-lines
                               "diff" "--name-only" "--cached" pathspec))))
         (untracked (and (not target)
                         (apply #'mbork-human-review--git-lines
                                "ls-files" "--others" "--exclude-standard" pathspec))))
    (seq-filter #'file-exists-p
                (mapcar (lambda (file) (expand-file-name file root))
                        (delete-dups (append tracked untracked))))))

(defun mbork-human-review--lint-coverage ()
  "Warn about changed files no item links to, and ones newer than this file.
Both mean the review file needs bringing up to date.  Warnings only: a
file may be covered by a Scope range under another item's link."
  (let ((root (and buffer-file-name
                   (locate-dominating-file buffer-file-name ".git"))))
    (when root
      (let ((linked (delq nil (mapcar (lambda (item)
                                        (mbork-discussion--link-file
                                         (mbork-discussion--first-link item)))
                                      (mbork-human-review--items))))
            (pos (or (mbork-discussion--section "Reading order") (point-min)))
            (written (file-attribute-modification-time
                      (file-attributes buffer-file-name))))
        (dolist (file (mbork-human-review--changed-files
                       root (mbork-human-review--target)))
          (let ((name (file-relative-name file root)))
            (unless (member file linked)
              (mbork-discussion--report pos 'warning
                                        "no item links to %s, which the change touches"
                                        name))
            (when (time-less-p written (file-attribute-modification-time
                                        (file-attributes file)))
              (mbork-discussion--report pos 'warning
                                        "%s changed after this file was last written"
                                        name))))))))

(defun mbork-human-review--lint ()
  (apply #'mbork-discussion--lint-sections
         "Reading order" mbork-discussion-general-section "Checks"
         (and (not (mbork-human-review--target)) '("Commit message")))
  (mbork-discussion--lint-tags)
  (mbork-discussion--lint-links)
  (mbork-human-review--lint-items)
  (mbork-human-review--lint-coverage)
  (mbork-discussion--lint-entries)
  (mbork-discussion--lint-setup '("TODO" "DONE")))

;;;###autoload
(defun mbork-human-review-lint-batch ()
  "Lint the file named on the command line; one finding per line on stdout.
Exit 1 when there is any error, 0 otherwise (warnings included)."
  (mbork-discussion--batch 'mbork-human-review-lint-batch
                           (lambda (file)
                             (mbork-human-review--collect file
                                                          #'mbork-human-review--lint))
                           (lambda (f) (eq (nth 1 f) 'error))
                           "Lint: clean"))

;;;; Archiving state

(defun mbork-human-review--state ()
  "Report the four things that must be settled before archiving."
  (mbork-discussion--state)
  (dolist (item (mbork-human-review--items "TODO"))
    (mbork-discussion--report item 'info "TODO: %s"
                              (mbork-discussion--headline-text item)))
  (dolist (step (mbork-human-review--steps "TODO"))
    (mbork-discussion--report step 'info "untested: %s"
                              (mbork-discussion--headline-text step))))

;;;###autoload
(defun mbork-human-review-state-batch ()
  "Report archiving blockers in the file named on the command line.
One per line on stdout, or \"Clear to archive\".  Exit 1 when there is
any blocker, 0 when clear."
  (mbork-discussion--batch 'mbork-human-review-state-batch
                           (lambda (file)
                             (mbork-human-review--collect file
                                                          #'mbork-human-review--state))
                           #'identity
                           "Clear to archive"))

(defun mbork-human-review--touched ()
  "Report every sign that mbork has worked on the review file.
An item or step out of TODO, an entry of his, and a thread he has moved
out of TO-MBORK.  None of them means he committed without touching it."
  (dolist (item (append (mbork-human-review--items) (mbork-human-review--steps)))
    (unless (equal (org-with-point-at item (org-get-todo-state)) "TODO")
      (mbork-discussion--report item 'info "not TODO: %s"
                                (mbork-discussion--headline-text item))))
  (goto-char (point-min))
  (while (re-search-forward mbork-discussion-entry-re nil t)
    (when (equal (match-string 1) mbork-discussion-user-name)
      (mbork-discussion--report (match-beginning 0) 'info "an entry of yours")))
  (pcase-dolist (`(,thread ,keyword ,_) (mbork-discussion--thread-states))
    (unless (equal keyword "TO-MBORK")
      (mbork-discussion--report thread 'info "%s: %s" keyword
                                (mbork-discussion--headline-text thread)))))

;;;###autoload
(defun mbork-human-review-untouched-batch ()
  "Check that the review file on the command line is untouched by mbork.
Untouched: every item and step in TODO, no entry of his, every thread in
TO-MBORK.  Prints the signs of work, or \"Untouched\"; exit 0 when
untouched, 1 otherwise."
  (mbork-discussion--batch 'mbork-human-review-untouched-batch
                           (lambda (file)
                             (mbork-human-review--collect file
                                                          #'mbork-human-review--touched))
                           #'identity
                           "Untouched"))

;;;; Archive names

(defconst mbork-human-review-archive-name-re
  (concat "\\`\\(?:human-review-\\)?\\([0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9]-[0-9]\\{4\\}\\)"
          "-\\([0-9a-f]\\{7,\\}\\)-\\(.+\\)\\.org\\'")
  "An archive's file name: human-review-, the commit's time, short hash, slug.
Older archives lack the prefix, and are still recognized.
The slug may end in --2, --3, ... for a second, third review of one
commit; a slug proper never holds two dashes in a row.")

(defconst mbork-human-review-successor-depth 1000
  "How many recent commits on any branch may succeed a rewritten one.")

(defun mbork-human-review--git (&rest args)
  "Run git with ARGS in `default-directory'.
Its trimmed stdout, or nil when git fails; stderr is discarded."
  (with-temp-buffer
    (when (zerop (apply #'call-process "git" nil '(t nil) nil args))
      (string-trim-right (buffer-string)))))

(defun mbork-human-review--git-pipe (command)
  "Run shell COMMAND (a git pipeline); its output lines."
  (split-string (shell-command-to-string command) "\n" t))

(defun mbork-human-review--commit-time (commit)
  "COMMIT's committer time, local, as it appears in an archive name."
  (mbork-human-review--git "log" "-1" "--format=%cd"
                           "--date=format-local:%Y-%m-%d-%H%M" commit))

(defun mbork-human-review--on-a-branch-p (commit)
  "Whether COMMIT is reachable from some local branch."
  (let ((branches (mbork-human-review--git "branch" "--contains" commit)))
    (and branches (not (string-empty-p branches)))))

(defun mbork-human-review--slug (subject)
  "SUBJECT as an archive-name slug: no leading tag like `fix:' or
`docs(api):', lowercase, runs of anything but letters and digits as one
dash."
  (let ((bare (replace-regexp-in-string
               "\\`[a-z]+\\(([^)]*)\\)?!?: *" "" subject)))
    (string-trim (replace-regexp-in-string "[^a-z0-9]+" "-" (downcase bare))
                 "-" "-")))

(defun mbork-human-review--successor (commit slug)
  "A commit on some branch that replaced COMMIT, as (HASH . HOW), or nil.
By patch ID first -- unchanged across a rebase that kept the diff -- and
then by a subject whose slug is SLUG or starts with it (older archives
shortened the slug by hand), which also finds an amend that changed the
diff.  HOW is \"patch-id\" or \"subject\"; an ambiguous
subject match is (nil . \"subject, ambiguous\")."
  (let* ((old (car (mbork-human-review--git-pipe
                    (format "git show %s 2>/dev/null | git patch-id --stable"
                            (shell-quote-argument commit)))))
         (old-id (and old (car (split-string old))))
         (by-patch
          (and old-id
               (seq-find
                (lambda (line) (string-prefix-p (concat old-id " ") line))
                (mbork-human-review--git-pipe
                 (format "git log -p --branches --max-count=%d | git patch-id --stable"
                         mbork-human-review-successor-depth))))))
    (if by-patch
        (cons (cadr (split-string by-patch)) "patch-id")
      (let ((matches
             (seq-filter
              (lambda (line)
                (let ((candidate (mbork-human-review--slug
                                  (substring line (1+ (string-search " " line))))))
                  (or (string= slug candidate)
                      (string-prefix-p (concat slug "-") candidate))))
              (split-string
               (or (mbork-human-review--git
                    "log" "--branches" "--format=%H %s"
                    (format "--max-count=%d" mbork-human-review-successor-depth))
                   "")
               "\n" t))))
        (pcase matches
          (`(,line) (cons (car (split-string line)) "subject"))
          ('nil nil)
          (_ (cons nil "subject, ambiguous")))))))

(defun mbork-human-review--archive-name (commit slug)
  "The archive name for COMMIT with SLUG."
  (format "human-review-%s-%s-%s.org" (mbork-human-review--commit-time commit)
          (substring commit 0 7) slug))

;; A finding about an archive name is (SEVERITY MESSAGE), or, when the
;; name has a known correct successor, (SEVERITY MESSAGE NEW-NAME NOTE):
;; NOTE is the line `--apply' adds under the archive's header.

(defun mbork-human-review--check-archive-name (name)
  "Findings about archive NAME; see above for their shape.
Run with `default-directory' inside the repository."
  (if (not (string-match mbork-human-review-archive-name-re name))
      (list (list 'error "not human-review-<YYYY-MM-DD-HHMM>-<hash>-<slug>.org"))
    (let ((time (match-string 1 name))
          (hash (match-string 2 name))
          (slug (match-string 3 name))
          (today (format-time-string "%Y-%m-%d")))
      (if (mbork-human-review--on-a-branch-p hash)
          (let ((committed (mbork-human-review--commit-time hash))
                (new-name (mbork-human-review--archive-name hash slug)))
            (unless (string= time committed)
              (list (list 'error
                          (format "named %s, committed %s: rename to %s"
                                  time committed new-name)
                          new-name
                          (format "Renamed %s: the commit's time changed from %s to %s."
                                  today time committed)))))
        (pcase (mbork-human-review--successor
                hash (replace-regexp-in-string "--[0-9]+\\'" "" slug))
          (`(nil . ,how)
           (list (list 'error (format "%s is on no branch; successor: %s"
                                      hash how))))
          (`(,new . ,how)
           (let ((new-name (mbork-human-review--archive-name new slug))
                 (short (substring new 0 7)))
             (list (list 'error
                         (format "%s is on no branch; rewritten as %s (by %s): rename to %s"
                                 hash short how new-name)
                         new-name
                         (format (concat "Renamed %s: the commit was re-made as ~%s~"
                                         " (found by %s); ~%s~ below is the commit"
                                         " as reviewed.")
                                 today short how hash)))))
          (_ (list (list 'error (format "%s is on no branch and nothing replaced it"
                                        hash)))))))))

(defun mbork-human-review--add-header-line (file line)
  "Insert LINE into FILE above its first headline, as a paragraph of its own."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (if (re-search-forward "^\\* " nil t)
        (beginning-of-line)
      (goto-char (point-max)))
    (insert line "\n\n")
    (write-region nil nil file nil 'silent)))

(defun mbork-human-review--rename-archive (dir name new-name note)
  "Rename archive NAME in DIR to NEW-NAME, with its RCS file, adding NOTE.
Return a line describing what was done.  Signal an error when NEW-NAME
is taken, or when a move fails; then nothing is left moved."
  (let ((old (expand-file-name name dir))
        (new (expand-file-name new-name dir))
        (old-rcs (expand-file-name (concat "RCS/" name ",v") dir))
        (new-rcs (expand-file-name (concat "RCS/" new-name ",v") dir)))
    (when (or (file-exists-p new) (file-exists-p new-rcs))
      (error "%s exists: give one of the two archives a suffix (--2, --3, ...)"
             new-name))
    ;; All or nothing: a failure after the first move undoes it, so an
    ;; archive is never left apart from its RCS file.
    (rename-file old new)
    (condition-case err
        (progn
          (when (file-exists-p old-rcs)
            (rename-file old-rcs new-rcs))
          (mbork-human-review--add-header-line new note))
      (error
       (when (file-exists-p new-rcs)
         (rename-file new-rcs old-rcs))
       (rename-file new old)
       (signal (car err) (cdr err))))
    (format "%s: renamed to %s; check it in, and update references to its old name"
            name new-name)))

;;;###autoload
(defun mbork-human-review-archive-names-batch ()
  "Check the archive names in the directory named on the command line.
Each name must carry the commit's current time and a hash that is on some
branch.  A rewritten commit (rebase, amend) is traced to its successor
and the new name proposed.  Prints one finding per line, or \"Archive
names: all current\"; exits 1 on any finding.

With `--apply' after the directory, also rename every archive that has a
proposed name: move the file and its RCS/<name>,v, and add a `Renamed'
line above its first headline.  It checks nothing in and touches no
other file; it refuses to rename onto an existing name.  Exits 1 when
anything is left unresolved."
  (let* ((dir (file-name-as-directory
               (expand-file-name
                (or (pop command-line-args-left)
                    (error "Usage: -f mbork-human-review-archive-names-batch DIR [--apply]")))))
         (do-apply (equal (car command-line-args-left) "--apply"))
         (default-directory dir)
         (any-finding nil)
         (any-left nil))
    (when do-apply (pop command-line-args-left))
    (dolist (name (remove mbork-human-review-live-name
                          (directory-files dir nil "\\.org\\'")))
      (pcase-dolist (`(,severity ,message ,new-name ,note)
                     (mbork-human-review--check-archive-name name))
        (setq any-finding t)
        (let ((done (and do-apply new-name
                         (condition-case err
                             (mbork-human-review--rename-archive dir name new-name note)
                           (error (setq message (error-message-string err))
                                  nil)))))
          (unless done
            (setq any-left t))
          (princ (concat (or done (format "%s: %s: %s" name severity message)) "\n")))))
    (unless any-finding
      (princ "Archive names: all current\n"))
    (kill-emacs (if any-left 1 0))))

;;;; Commit message

(defun mbork-human-review--commit-messages ()
  "The example blocks under `* Commit message', unescaped."
  (let ((section (or (mbork-discussion--section "Commit message")
                     (user-error "No `* Commit message' section")))
        acc)
    (org-with-point-at section
      (let ((end (save-excursion (org-end-of-subtree t t) (point))))
        (while (re-search-forward "^[ \t]*#\\+begin_example.*\n" end t)
          (let ((start (point)))
            (when (re-search-forward "^[ \t]*#\\+end_example" end t)
              (push (org-unescape-code-in-string
                     (string-trim-right
                      (buffer-substring-no-properties start
                                                      (match-beginning 0))))
                    acc))))))
    (nreverse acc)))

;;;###autoload
(defun mbork-human-review-copy-commit-message ()
  "Copy a commit message from `* Commit message', chosen by subject line.
Warn when the subject is longer than `mbork-human-review-max-subject-length'."
  (interactive)
  (let* ((messages (with-current-buffer (mbork-human-review--buffer)
                     (org-with-wide-buffer
                      (mbork-human-review--commit-messages))))
         (subjects (mapcar (lambda (m) (car (split-string m "\n"))) messages))
         (text
          (pcase (length messages)
            (0 (user-error "No example blocks under `* Commit message'"))
            (1 (car messages))
            (_ (nth (seq-position subjects
                                  (completing-read "Commit message: "
                                                   subjects nil t))
                    messages))))
         (subject (car (split-string text "\n"))))
    (kill-new text)
    (if (and mbork-human-review-max-subject-length
             (> (length subject) mbork-human-review-max-subject-length))
        (progn (ding)
               (message "Copied, but the subject is %d characters (max %d): %s"
                        (length subject) mbork-human-review-max-subject-length
                        subject))
      (message "Copied: %s" subject))))

;;;; Registration

(defun mbork-human-review--menu-p ()
  "Non-nil where the human-review columns belong in the review menu.
In the review file itself, and in any buffer that is not a discussion file
of another workflow while a review file exists above it."
  (if (mbork-discussion-buffer-p)
      (mbork-human-review--in-review-buffer-p)
    (ignore-errors (mbork-human-review-file))))

(mbork-discussion-register-workflow
 :name "human-review"
 :file-p #'mbork-human-review--in-review-buffer-p
 :lint #'mbork-human-review--lint
 :state #'mbork-human-review--state
 :across '(("v" "human review" mbork-human-review-visit
            :if mbork-human-review--file-exists-p))
 :next (lambda (backward arg) (mbork-human-review--goto-next arg backward))
 :next-p #'mbork-human-review--menu-p
 :menu '(["Human review: read"
          :if mbork-human-review--menu-p
          ("d" "done, then next" mbork-human-review-done)]
         ["Human review: ask"
          :if mbork-human-review--menu-p
          ("a" "ask here" mbork-human-review-ask-here)
          ("A" "ask (in review)" mbork-human-review-ask)
          ("c" "commit message" mbork-human-review-copy-commit-message)])
 :help "\
Human review (in mbork.local/human-reviews/human-review.org, or a source buffer below it)
  n  next: unread answer (TO-MBORK) first, else next TODO item, whose
     link opens in the other window, else (once every item is DONE)
     next TODO test step.  C-u: items and steps only; C-u C-u: threads
  p  previous: the same, backwards
  d  mark the current item or test step DONE, open the next one.  From
     a source buffer: the item last opened, else the one whose Scope
     covers point
  a  ask here: from a source buffer, a question about point; prompts
     where it goes, defaulting to the item covering point
  A  ask in the review file: under the item, test step or Checks at
     point, else General discussion (with a link).  C-u: always there
  c  copy a commit message from * Commit message
  s  in the review file: what still blocks archiving
")

(provide 'mbork-human-review)

;;; mbork-human-review.el ends here

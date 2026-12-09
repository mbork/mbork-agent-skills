;;; mbork-blind-review.el --- Checks for blind-review files  -*- lexical-binding: t; -*-

;;; Commentary:

;; The lint and the state check for the Org files /blind-review writes to
;; mbork.local/blind-reviews/.  A finding is a level-2 headline under
;; `* Findings', in TODO until mbork decides it: FIX (claude is to fix it,
;; then sets FIXED, and mbork ACCEPTED once satisfied), WONTFIX, INVALID
;; or LATER (claude is to file it in the project's backlog, then sets
;; FILED and adds a `Backlog' line).  Threads, entries, the
;; hand-off and the menu on C-c r come from `mbork-discussion'; this file
;; registers its checks, its commands and its menu column there.  Part of
;; the mbork-threads skill; load it through mbork-threads.el.

;;; Code:

(require 'org)
(require 'subr-x)
(require 'cl-lib)
(eval-and-compile
  (add-to-list 'load-path (file-name-directory
                           (or load-file-name byte-compile-current-file
                               buffer-file-name))))
(require 'mbork-discussion)

(defconst mbork-blind-review-finding-keywords
  '("TODO" "FIX" "FIXED" "LATER" "ACCEPTED" "FILED" "WONTFIX" "INVALID")
  "The finding sequence.
Not done: TODO (undecided), FIX (mbork wants it fixed, so it waits on
claude), FIXED (claude's: fixed, waiting on mbork to accept the fix) and
LATER (mbork's: valid, not now, so it waits on claude to file it in the
project's backlog).  Done: ACCEPTED and WONTFIX, INVALID (mbork's), and
FILED (claude's: a LATER finding filed in the backlog; no rejection).")

;;;; Findings

(defun mbork-blind-review-buffer-p ()
  "Non-nil when the current buffer visits a blind-review file."
  (and (mbork-discussion-buffer-p)
       (string-match-p "/blind-reviews/[^/]+\\.org\\'" buffer-file-name)))

(defun mbork-blind-review--finding-at-point ()
  "Marker of the finding enclosing point, or nil."
  (save-excursion
    (when (ignore-errors (org-back-to-heading t) t)
      (while (and (> (org-current-level) 2) (org-up-heading-safe)))
      (let ((here (point-marker)))
        (seq-find (lambda (m) (= m here)) (mbork-blind-review--findings))))))

(defun mbork-blind-review--findings (&optional keyword)
  "Markers of all findings, only those in KEYWORD if non-nil."
  (let ((section (mbork-discussion--section "Findings")))
    (when section
      (let ((end (org-with-point-at section
                   (save-excursion (org-end-of-subtree t t) (point)))))
        (seq-filter
         (lambda (marker)
           (and (< section marker end)
                (org-with-point-at marker
                  (and (= (org-current-level) 2)
                       (or (null keyword)
                           (equal (org-get-todo-state) keyword))))))
         (mbork-discussion--map-headlines #'always))))))

;;;; Reading

(defun mbork-blind-review--goto-next (backward)
  "Move to the next unread answer, else the next undecided finding.
Backwards if BACKWARD.  A finding's first link opens in another window."
  (unless (mbork-blind-review-buffer-p)
    (user-error "Not in a blind-review file"))
  (let* ((from (point))
         (thread (mbork-discussion--pick (mbork-discussion--threads "TO-MBORK")
                                         from backward))
         (finding (and (not thread)
                       (mbork-discussion--pick (mbork-blind-review--findings "TODO")
                                               from backward))))
    (cond (thread (mbork-discussion--open-thread thread))
          (finding
           (goto-char finding)
           (org-fold-show-context 'link-search)
           (org-fold-show-entry)
           (let ((link (mbork-discussion--first-link finding)))
             (when link
               (save-excursion
                 (org-link-open-from-string (concat "[[" link "]]")))))
           (message "%s" (mbork-discussion--headline-text finding)))
          (t (message "Nothing left: no TO-MBORK threads, no undecided findings")))))

;;;###autoload
(defun mbork-blind-review-next ()
  "Go to the next unread answer (TO-MBORK), else the next undecided finding.
A finding's link opens in another window."
  (interactive)
  (mbork-blind-review--goto-next nil))

;;;###autoload
(defun mbork-blind-review-prev ()
  "Like `mbork-blind-review-next', backwards."
  (interactive)
  (mbork-blind-review--goto-next t))

;;;; Deciding

(defun mbork-blind-review--fix-options (finding)
  "The letters of FINDING's alternative fixes (- Fix A :: ...), in order."
  (org-with-point-at finding
    (let ((body (mbork-discussion--body)) (start 0) acc)
      (while (string-match "^[ \t]*- Fix \\([A-Z]\\) ::" body start)
        (push (match-string 1 body) acc)
        (setq start (match-end 0)))
      (nreverse acc))))

(defun mbork-blind-review--recommended-option (finding)
  "The option FINDING's recommendation names, as in FIX (B), or nil."
  (org-with-point-at finding
    (let ((body (mbork-discussion--body)))
      (and (string-match "Recommendation\\*? ::[ \t]*FIX (\\([A-Z]\\))" body)
           (match-string 1 body)))))

;;;###autoload
(defun mbork-blind-review-fix ()
  "Mark the finding at point FIX: claude is to fix it on the next /ping-pong.
When the finding offers several fixes (- Fix A :: ..., - Fix B :: ...),
prompt for one, defaulting to the recommended one, and record it in the
CHOICE property."
  (interactive)
  (unless (mbork-blind-review-buffer-p)
    (user-error "Not in a blind-review file"))
  (let* ((finding (or (mbork-blind-review--finding-at-point)
                      (user-error "Not inside a finding")))
         (options (mbork-blind-review--fix-options finding)))
    (when (equal (org-with-point-at finding (org-get-todo-state)) "ACCEPTED")
      (user-error "Already ACCEPTED; set another keyword with C-c C-t first"))
    (when options
      (let* ((default (or (org-entry-get finding "CHOICE")
                          (mbork-blind-review--recommended-option finding)
                          (car options)))
             (choice (completing-read (format "Which fix (default %s): " default)
                                      options nil t nil nil default)))
        (org-entry-put finding "CHOICE" choice)))
    (mbork-discussion--set-keyword finding "FIX")
    (message "FIX%s: %s"
             (if options (format " (%s)" (org-entry-get finding "CHOICE")) "")
             (mbork-discussion--headline-text finding))))

;;;###autoload
(defun mbork-blind-review-accept ()
  "Mark the FIXED finding at point ACCEPTED: the fix is fine.
Not satisfied?  Set it back to FIX instead, with a thread saying why."
  (interactive)
  (unless (mbork-blind-review-buffer-p)
    (user-error "Not in a blind-review file"))
  (let ((finding (or (mbork-blind-review--finding-at-point)
                     (user-error "Not inside a finding"))))
    (unless (equal (org-with-point-at finding (org-get-todo-state)) "FIXED")
      (user-error "Not FIXED: only a fix can be accepted"))
    (mbork-discussion--set-keyword finding "ACCEPTED")
    (message "ACCEPTED: %s" (mbork-discussion--headline-text finding))))

(defun mbork-blind-review--read-reason (finding prompt)
  "Read FINDING's REASON property with PROMPT, the old one as initial input.
Set it, or remove it on empty input; return it, or nil when removed."
  (let* ((old (org-entry-get finding "REASON"))
         (reason (string-trim (read-string prompt old))))
    (if (string-empty-p reason)
        (progn (org-entry-delete finding "REASON")
               nil)
      (org-entry-put finding "REASON" reason)
      reason)))

(defun mbork-blind-review--decide (keyword &optional ask-reason)
  "Set the finding at point to KEYWORD, one of mbork's decisions.
With ASK-REASON, then prompt for its REASON property; empty input leaves
none.  Refuse on a finding already settled by claude's FILED or by
ACCEPTED."
  (unless (mbork-blind-review-buffer-p)
    (user-error "Not in a blind-review file"))
  (let* ((finding (or (mbork-blind-review--finding-at-point)
                      (user-error "Not inside a finding")))
         (state (org-with-point-at finding (org-get-todo-state))))
    (when (member state '("ACCEPTED" "FILED"))
      (user-error "Already %s; set another keyword with C-c C-t first" state))
    (mbork-discussion--set-keyword finding keyword)
    (let ((reason (and ask-reason
                       (mbork-blind-review--read-reason
                        finding (format "%s, reason (empty: none): " keyword)))))
      (message "%s: %s%s" keyword (mbork-discussion--headline-text finding)
               (if reason (format " -- %s" reason) "")))))

;;;###autoload
(defun mbork-blind-review-wontfix ()
  "Mark the finding at point WONTFIX: valid, but not to be fixed.
Then prompt for the REASON property; empty input leaves none."
  (interactive)
  (mbork-blind-review--decide "WONTFIX" t))

;;;###autoload
(defun mbork-blind-review-invalid ()
  "Mark the finding at point INVALID: the finding is wrong.
Then prompt for the REASON property; empty input leaves none."
  (interactive)
  (mbork-blind-review--decide "INVALID" t))

;;;###autoload
(defun mbork-blind-review-later ()
  "Mark the finding at point LATER: valid, not now; claude files it.
No REASON prompt, the backlog entry says enough; `mbork-blind-review-reason'
sets one anyway."
  (interactive)
  (mbork-blind-review--decide "LATER"))

;;;###autoload
(defun mbork-blind-review-reason ()
  "Set the REASON property of the finding at point, prompting for it.
The reason for a decision -- WONTFIX, INVALID, LATER -- goes here rather
than into a thread, where an entry plus a closed thread would be a state
slip; later reviews read it when they meet the same finding again."
  (interactive)
  (unless (mbork-blind-review-buffer-p)
    (user-error "Not in a blind-review file"))
  (let* ((finding (or (mbork-blind-review--finding-at-point)
                      (user-error "Not inside a finding")))
         (reason (mbork-blind-review--read-reason finding "Reason: ")))
    (if reason
        (message "REASON: %s" reason)
      (message "REASON removed"))))

(defun mbork-blind-review--filed-p (finding)
  "Non-nil when FINDING's body has a `Backlog' line saying where it went."
  (org-with-point-at finding
    (string-match-p "^[ \t]*Backlog " (mbork-discussion--body))))

(defun mbork-blind-review--claude-waiting ()
  "The findings waiting on claude, as (MARKER . LABEL).
Those in FIX, and those in LATER: to file in the backlog."
  (mapcar (lambda (finding)
            (cons finding
                  (format "%s: %s"
                          (org-with-point-at finding (org-get-todo-state))
                          (mbork-discussion--headline-text finding))))
          (append (mbork-blind-review--findings "FIX")
                  (mbork-blind-review--findings "LATER"))))

;;;; Lint

(defun mbork-blind-review--lint-findings ()
  "Every finding: a finding keyword, a priority cookie, a unique CUSTOM_ID."
  (let ((ids (make-hash-table :test #'equal)))
    (dolist (finding (mbork-blind-review--findings))
      (let ((id (org-entry-get finding "CUSTOM_ID")))
        (cond ((null id)
               (mbork-discussion--report finding 'error
                                         "finding without a CUSTOM_ID"))
              ((gethash id ids)
               (mbork-discussion--report finding 'error
                                         "CUSTOM_ID %s used twice" id))
              (t (puthash id t ids))))))
  (dolist (finding (mbork-blind-review--findings))
    (org-with-point-at finding
      (unless (member (org-get-todo-state) mbork-blind-review-finding-keywords)
        (mbork-discussion--report finding 'error
                                  "finding without one of %s"
                                  (string-join mbork-blind-review-finding-keywords "/")))
      (unless (string-match-p org-priority-regexp
                              (buffer-substring-no-properties
                               (line-beginning-position) (line-end-position)))
        (mbork-discussion--report finding 'error
                                  "finding without a priority cookie [#A]-[#C]"))
      (when (and (equal (org-get-todo-state) "FILED")
                 (not (mbork-blind-review--filed-p finding)))
        (mbork-discussion--report finding 'error
                                  "FILED without a `Backlog <timestamp>: <where>' line")))
    (let ((options (mbork-blind-review--fix-options finding))
          (choice (org-entry-get finding "CHOICE")))
      (cond ((and choice (not (member choice options)))
             (mbork-discussion--report finding 'error
                                       "CHOICE %s names no - Fix %s :: option"
                                       choice choice))
            ((and options (not choice)
                  (equal (org-with-point-at finding (org-get-todo-state)) "FIX"))
             (mbork-discussion--report finding 'error
                                       "FIX with several fixes but no CHOICE (C-c r f)"))))))

(defun mbork-blind-review--lint ()
  (mbork-discussion--lint-sections "Findings" "Counts")
  (mbork-discussion--lint-tags)
  (mbork-discussion--lint-links)
  (mbork-blind-review--lint-findings)
  (mbork-discussion--lint-entries)
  (mbork-discussion--lint-setup mbork-blind-review-finding-keywords))

;;;###autoload
(defun mbork-blind-review-lint-batch ()
  "Lint the blind-review file named on the command line.
One finding per line on stdout; exit 1 when there is any error."
  (mbork-discussion--batch 'mbork-blind-review-lint-batch
                           (lambda (file)
                             (mbork-discussion--collect file
                                                        #'mbork-blind-review--lint))
                           (lambda (f) (eq (nth 1 f) 'error))
                           "Lint: clean"))

;;;; State

(defun mbork-blind-review--state ()
  "Unsettled threads, and findings undecided, still to fix or to accept."
  (mbork-discussion--state)
  (dolist (finding (mbork-blind-review--findings "TODO"))
    (mbork-discussion--report finding 'info "undecided: %s"
                              (mbork-discussion--headline-text finding)))
  (dolist (finding (mbork-blind-review--findings "FIXED"))
    (mbork-discussion--report finding 'info "fixed, to accept: %s"
                              (mbork-discussion--headline-text finding)))
  (pcase-dolist (`(,finding . ,label) (mbork-blind-review--claude-waiting))
    (mbork-discussion--report finding 'info "%s" label)))

;;;###autoload
(defun mbork-blind-review-state-batch ()
  "Report what is not settled in the blind-review file on the command line.
One per line on stdout, or \"Settled\"; exit 1 when anything is open."
  (mbork-discussion--batch 'mbork-blind-review-state-batch
                           (lambda (file)
                             (mbork-discussion--collect file
                                                        #'mbork-blind-review--state))
                           #'identity
                           "Settled"))

;;;; Across reviews

(defun mbork-blind-review--dir ()
  "The blind-review directory of the repository, absolute, or nil."
  (let ((private (mbork-discussion--private-dir)))
    (and private
         (let ((dir (expand-file-name "blind-reviews" private)))
           (and (file-directory-p dir) dir)))))

(defun mbork-blind-review--newest ()
  "The newest review file of the repository, or nil."
  (let ((dir (mbork-blind-review--dir)))
    (and dir (car (last (mbork-blind-review--files dir))))))

;;;###autoload
(defun mbork-blind-review-visit-newest ()
  "Visit the newest blind review of the repository."
  (interactive)
  (find-file (or (mbork-blind-review--newest)
                 (user-error "No blind review in this repository"))))

(defun mbork-blind-review--files (dir)
  "The review files in DIR, oldest first."
  (directory-files dir t "\\`\\(?:blind-review-\\)?[0-9].*[0-9a-z]\\.org\\'"))

(defun mbork-blind-review--reason (finding)
  "Why FINDING was decided as it was: its REASON property, or nil."
  (org-entry-get finding "REASON"))

(defun mbork-blind-review--dir-arg (command)
  "The directory named on the command line, for batch COMMAND."
  (file-name-as-directory
   (expand-file-name (or (pop command-line-args-left)
                         (error "Usage: -f %s DIR" command)))))

;;;###autoload
(defun mbork-blind-review-rejected-batch ()
  "List every WONTFIX, INVALID, LATER and FILED finding in the reviews in DIR.
DIR is named on the command line.  One line per finding: file, line,
keyword, headline, its first link and its REASON property.  LATER and
FILED are listed too, though they are no rejection, so that a new review
can say a finding was deferred rather than raise it as new."
  (let ((dir (mbork-blind-review--dir-arg 'mbork-blind-review-rejected-batch)))
    (dolist (file (mbork-blind-review--files dir))
      (with-current-buffer (find-file-noselect file)
        (dolist (keyword '("WONTFIX" "INVALID" "LATER" "FILED"))
          (dolist (finding (mbork-blind-review--findings keyword))
            (princ (format "%s:%d: %s %s | %s | reason: %s\n"
                           (file-name-nondirectory file)
                           (line-number-at-pos finding t)
                           keyword
                           (mbork-discussion--headline-text finding)
                           (or (mbork-discussion--first-link finding) "no link")
                           (or (mbork-blind-review--reason finding) "none")))))))
    (kill-emacs 0)))

(defconst mbork-blind-review-lenses
  '("security" "correctness" "tests" "dry" "style" "generalist")
  "The lens tags, as findings carry them.")

(defun mbork-blind-review--tiers ()
  "The lens -> tier alist from the buffer's header.
Its `- Lenses ::' entry, or an older file's `Lenses:' line."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "^\\(?:- Lenses ::\\|Lenses:\\) *\\(.*\\)$" nil t)
      (let ((line (match-string-no-properties 1)) (start 0) acc)
        (while (string-match "\\([A-Za-z]+\\) *(\\([a-z-]+\\))" line start)
          (push (cons (downcase (match-string 1 line)) (match-string 2 line)) acc)
          (setq start (match-end 0)))
        acc))))

;;;###autoload
(defun mbork-blind-review-stats-batch ()
  "Count findings per lens and tier, by outcome, over the reviews in DIR.
DIR is named on the command line.  Prints an Org table: lens, tier,
fixed (ACCEPTED), wontfix, invalid, later, undecided (TODO, FIX or FIXED
not yet accepted), and the share of decided findings that were INVALID."
  (let ((dir (mbork-blind-review--dir-arg 'mbork-blind-review-stats-batch))
        (counts (make-hash-table :test #'equal)))
    (dolist (file (mbork-blind-review--files dir))
      (with-current-buffer (find-file-noselect file)
        (let ((tiers (mbork-blind-review--tiers)))
          (dolist (finding (mbork-blind-review--findings))
            (let ((keyword (org-with-point-at finding (org-get-todo-state))))
              (dolist (lens (org-with-point-at finding (org-get-tags nil t)))
                (when (member lens mbork-blind-review-lenses)
                  (let* ((key (cons lens (or (cdr (assoc lens tiers)) "?")))
                         (row (or (gethash key counts) (list 0 0 0 0 0))))
                    (cl-incf (nth (pcase keyword
                                    ("ACCEPTED" 0) ("WONTFIX" 1) ("INVALID" 2)
                                    ((or "LATER" "FILED") 3)
                                    (_ 4))
                                  row))
                    (puthash key row counts)))))))))
    (princ "| lens | tier | fixed | wontfix | invalid | later | undecided | invalid share |\n")
    (princ "|------+------+-------+---------+---------+-------+-----------+---------------|\n")
    (let (keys)
      (maphash (lambda (k _) (push k keys)) counts)
      (dolist (key (sort keys (lambda (a b) (string< (format "%s" a) (format "%s" b)))))
        (pcase-let ((`(,fixed ,wontfix ,invalid ,later ,undecided) (gethash key counts)))
          (let ((decided (+ fixed wontfix invalid later)))
            (princ (format "| %s | %s | %d | %d | %d | %d | %d | %s |\n"
                           (car key) (cdr key) fixed wontfix invalid later undecided
                           (if (zerop decided) "-"
                             (format "%d%%" (round (* 100.0 invalid) decided)))))))))
    (kill-emacs 0)))

;;;; Registration

(mbork-discussion-register-workflow
 :name "blind-review"
 :file-p #'mbork-blind-review-buffer-p
 :lint #'mbork-blind-review--lint
 :state #'mbork-blind-review--state
 :claude-waiting #'mbork-blind-review--claude-waiting
 :mbork-waiting '("TODO" "FIXED")
 :across '(("b" "newest blind review" mbork-blind-review-visit-newest
            :if mbork-blind-review--newest))
 :next (lambda (backward _arg) (mbork-blind-review--goto-next backward))
 :menu '(["Blind review"
          :if mbork-blind-review-buffer-p
          ("f" "fix this finding" mbork-blind-review-fix)
          ("k" "accept the fix" mbork-blind-review-accept)
          ("W" "won't fix" mbork-blind-review-wontfix)
          ("I" "invalid" mbork-blind-review-invalid)
          ("L" "later" mbork-blind-review-later)
          ("R" "reason" mbork-blind-review-reason)])
 :help "\
Blind review (in mbork.local/blind-reviews/*.org)
  n  next: unread answer (TO-MBORK) first, else the next undecided
     (TODO) finding, whose link opens in the other window
  p  previous: the same, backwards
  w  (anywhere) also lists every blind review's TODO and FIXED findings
  f  mark the finding at point FIX: claude fixes it on the next
     /ping-pong and sets FIXED.  With several fixes on offer, prompts
     for one (default: the recommended one) and sets CHOICE.  Also on a FIXED one whose fix is not
     good enough (say why in a thread)
  k  accept the fix of the FIXED finding at point: ACCEPTED
  W  mark the finding at point WONTFIX, then prompt for its REASON
     (empty input: none)
  I  mark the finding at point INVALID, then prompt for its REASON
     (empty input: none)
  L  mark the finding at point LATER (valid, not now): claude files it
     in the backlog on the next /ping-pong and sets FILED
  R  set the REASON property of the finding at point: why it is WONTFIX,
     INVALID or LATER.  Empty input removes it
  FIXED is claude's; the review is settled once every fix is ACCEPTED.
")

(provide 'mbork-blind-review)

;;; mbork-blind-review.el ends here

;;; mbork-discussion.el --- Threaded discussions in Org files  -*- lexical-binding: t; -*-

;;; Commentary:

;; Threads between mbork and claude in an Org file: a headline whose TODO
;; keyword (TO-CLAUDE, TO-MBORK, CLOSED) names whose turn it is, and
;; append-only entries "- <who> [<inactive timestamp>] ...".  This file has
;; the parts every such file shares: locating and writing threads and
;; entries, building links into source files, replying and closing, the
;; hand-off (/ping-pong), the entry and link lint, the thread half of the
;; state check, and the menu on C-c r.  Workflows built on it register their
;; own checks and menu columns with `mbork-discussion-register-workflow'.
;;
;; Part of the mbork-threads skill; load it through mbork-threads.el.
;;
;; A discussion buffer is an Org buffer visiting a file whose TODO keywords
;; include TO-CLAUDE.
;;
;; Nothing here sets CLOSED on its own initiative.

;;; Code:

(require 'org)
(require 'org-agenda)
(require 'transient)
(require 'add-log)
(require 'subr-x)
(require 'cl-lib)

;; Constants, not options: the keywords (TO-MBORK), the templates and the
;; skills spell these out too, so changing one here alone would only make
;; the code and the rules disagree.

(defconst mbork-discussion-user-name "mbork"
  "The author field this package writes in thread entries.")

(defconst mbork-discussion-private-dir "mbork.local"
  "The directory, at a repository's root, that holds mbork's private files.
Discussion files live there: reviews, notes.  It is never committed.")

(defconst mbork-discussion-peer-name "claude"
  "The author on the other side of every thread.")

(defconst mbork-discussion-thread-keywords '("TO-CLAUDE" "AGREED" "TO-MBORK" "CLOSED")
  "The thread sequence.  TO-CLAUDE and AGREED wait on claude: AGREED is
mbork's go-ahead for what claude proposed, set without an entry.")

(defconst mbork-discussion-tags-column -77
  "Where discussion files align headline tags: ending in column 77.")

(defconst mbork-discussion-entry-re "^- \\([[:alpha:]]+\\) ?\\[[0-9]"
  "The start of an entry line: dash in column 0, author, a bracket, a digit.
Loose on purpose -- any case, an optional space -- so that a malformed entry
still counts as one and the lint reports it; the digit keeps out a list
item that merely starts with a link.  `mbork-discussion-stamp-re' is the
strict half.")

(defconst mbork-discussion-stamp-re
  "\\[[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9] [A-Za-z]+ [0-9][0-9]:[0-9][0-9]\\]"
  "A full inactive Org timestamp: date, day name, time.")

;;;; Locating things

(defun mbork-discussion-buffer-p ()
  "Non-nil when the current buffer is a discussion file."
  (and buffer-file-name
       (derived-mode-p 'org-mode)
       (member "TO-CLAUDE" org-todo-keywords-1)))

(defun mbork-discussion--require-buffer ()
  (unless (mbork-discussion-buffer-p)
    (user-error "Not in a discussion file (no TO-CLAUDE keyword)")))

(defun mbork-discussion--section (title)
  "Marker of the top-level headline TITLE, or nil."
  (org-with-wide-buffer
   (goto-char (point-min))
   (when (re-search-forward (format "^\\* +%s[ \t]*$" (regexp-quote title)) nil t)
     (copy-marker (line-beginning-position)))))

(defconst mbork-discussion-general-section "General discussion"
  "The top-level section for threads about a whole file's topic.")

(defconst mbork-discussion-general-section-old-names '("Threads")
  "Earlier names of `mbork-discussion-general-section', still recognized.")

(defun mbork-discussion--general-section-p (title)
  "Non-nil when TITLE names the general-discussion section."
  (member title (cons mbork-discussion-general-section
                      mbork-discussion-general-section-old-names)))

(defun mbork-discussion--general-section ()
  "Marker of the general-discussion section, or nil."
  (seq-some #'mbork-discussion--section
            (cons mbork-discussion-general-section
                  mbork-discussion-general-section-old-names)))

(defun mbork-discussion--ensure-general-section ()
  "Marker of the general-discussion section, inserting it if absent.
A new one goes right above `* Org setup', or at the end of the buffer."
  (or (mbork-discussion--general-section)
      (org-with-wide-buffer
       (let ((setup (mbork-discussion--section "Org setup")))
         (goto-char (or setup (point-max)))
         (unless (bolp) (insert "\n"))
         (let ((start (point)))
           (insert "* " mbork-discussion-general-section "\n\n")
           (copy-marker start))))))

(defun mbork-discussion--thread-p ()
  "Non-nil when the headline at point is a thread."
  (member (org-get-todo-state) mbork-discussion-thread-keywords))

(defun mbork-discussion--thread-at-point ()
  "Marker of the thread enclosing point, or nil."
  (save-excursion
    (when (ignore-errors (org-back-to-heading t) t)
      (catch 'found
        (while t
          (when (mbork-discussion--thread-p)
            (throw 'found (point-marker)))
          (unless (org-up-heading-safe)
            (throw 'found nil)))))))

(defun mbork-discussion--body-end ()
  "End of the current headline's own body: before its first child headline.
This is where an entry goes -- not `org-end-of-subtree', which would put it
after any thread under the headline."
  (save-excursion
    (org-back-to-heading t)
    (let ((limit (save-excursion (org-end-of-subtree t t) (point))))
      (forward-line 1)
      (if (re-search-forward org-outline-regexp-bol limit t)
          (match-beginning 0)
        limit))))

(defun mbork-discussion--body ()
  "Text of the body of the headline at point, without child headlines."
  (save-excursion
    (org-back-to-heading t)
    (buffer-substring-no-properties (line-beginning-position 2)
                                    (mbork-discussion--body-end))))

(defun mbork-discussion--last-entry-author ()
  "Author of the last entry in the body of the headline at point, or nil."
  (save-excursion
    (org-back-to-heading t)
    (let ((last-entry (car (last (mbork-discussion--entries (point))))))
      (when last-entry
        (goto-char last-entry)
        (looking-at mbork-discussion-entry-re)
        (match-string 1)))))

(defun mbork-discussion--map-headlines (pred)
  "Markers of all headlines for which PRED, called on the headline, is non-nil."
  (org-with-wide-buffer
   (goto-char (point-min))
   (let (acc)
     (while (re-search-forward org-outline-regexp-bol nil t)
       (save-excursion
         (beginning-of-line)
         (when (funcall pred)
           (push (point-marker) acc))))
     (nreverse acc))))

(defun mbork-discussion--threads (keyword)
  "Markers of all threads in KEYWORD."
  (mbork-discussion--map-headlines
   (lambda () (equal (org-get-todo-state) keyword))))

(defun mbork-discussion--headline-text (marker)
  (org-with-point-at marker
    (org-get-heading t t t t)))

(defun mbork-discussion--first-link (marker)
  "The first link in the body of the headline at MARKER, raw, or nil."
  (org-with-point-at marker
    (let ((body (mbork-discussion--body)))
      (when (string-match org-link-bracket-re body)
        (match-string 1 body)))))

(defun mbork-discussion--pick (markers from backward)
  "The first of MARKERS after FROM (before, if BACKWARD), wrapping around."
  (if backward
      (or (car (last (seq-filter (lambda (m) (< m from)) markers)))
          (car (last markers)))
    (or (seq-find (lambda (m) (> m from)) markers)
        (car markers))))

(defun mbork-discussion--entries (thread)
  "Starts of the entries in THREAD's own body, oldest first."
  (org-with-point-at thread
    (let ((end (mbork-discussion--body-end)) acc)
      (forward-line 1)
      (while (re-search-forward mbork-discussion-entry-re end t)
        (push (match-beginning 0) acc))
      (nreverse acc))))

(defun mbork-discussion--thread-lines (thread)
  "Screen lines THREAD's subtree takes in the selected window, as now folded.
They run up to the next headline, so the blank lines before it count: a
thread that fits shows a blank line below it, the sign that it is whole."
  (org-with-point-at thread
    (count-screen-lines thread (save-excursion (org-end-of-subtree t t) (point)))))

(defun mbork-discussion--fold-to-fit (thread height)
  "Fold THREAD's entries, oldest first, until it fits in HEIGHT screen lines.
The last two entries stay unfolded, even when the thread does not fit."
  (org-with-point-at thread
    (let ((entries (butlast (mbork-discussion--entries thread) 2)))
      (while (and entries
                  (> (mbork-discussion--thread-lines thread) height))
        (goto-char (pop entries))
        (org-list-set-item-visibility (point) (org-list-struct) 'folded)))))

(defun mbork-discussion--scroll-margin (height)
  "The scroll margin Emacs keeps at the top of a window HEIGHT lines high.
`scroll-margin', clamped as redisplay clamps it: by `maximum-scroll-margin'
of the height, and to less than half the window."
  (let ((ratio (max 0.0 (min 0.5 maximum-scroll-margin))))
    (max 0 (min scroll-margin (/ (1- height) 2) (floor (* ratio height))))))

(defun mbork-discussion--open-thread (thread)
  "Show THREAD's subtree with its context, and echo its headline.
Old entries are folded so that the thread fits in the window, its headline
at the top (below the scroll margin)."
  (goto-char thread)
  (org-fold-show-context 'link-search)
  (org-fold-show-subtree)
  (when (eq (window-buffer) (current-buffer))
    (let ((height (window-body-height)))
      (mbork-discussion--fold-to-fit
       thread (- height (mbork-discussion--scroll-margin height))))
    (recenter 0))
  (message "%s" (mbork-discussion--headline-text thread)))

;;;; Links in the file

(defun mbork-discussion--parse-file-link (link)
  "Split a raw file: LINK into (ABSOLUTE-FILE . SEARCH-OR-NIL), or nil.
Relative paths are relative to the current buffer's file."
  (let ((link (org-link-unescape link)))
    (when (string-match "\\`file:\\([^:]+\\)\\(?:::\\(.*\\)\\)?\\'" link)
      (cons (expand-file-name (match-string 1 link)
                              (file-name-directory buffer-file-name))
            (match-string 2 link)))))

(defun mbork-discussion--link-file (link)
  "Absolute file named by a raw file: LINK, or nil."
  (and link (car (mbork-discussion--parse-file-link link))))

;;;; Writing

(defun mbork-discussion--stamp ()
  "Now, as a full inactive Org timestamp with an English day name."
  (let ((system-time-locale "C"))
    (format-time-string "[%Y-%m-%d %a %H:%M]")))

(defun mbork-discussion--entry-start ()
  (concat "- " mbork-discussion-user-name " " (mbork-discussion--stamp) " "))

(defun mbork-discussion--set-keyword (marker keyword)
  "Set the TODO keyword at MARKER to KEYWORD, with no logging or blocking."
  (org-with-point-at marker
    (let ((org-inhibit-logging t)
          (org-log-done nil)
          (org-todo-log-states nil)
          (org-enforce-todo-dependencies nil)
          (org-enforce-todo-checkbox-dependencies nil))
      (org-todo keyword))))

(defun mbork-discussion--insert-at-end (end first-line-prefix text
                                            &optional blank-after)
  "Replace the whitespace before END with FIRST-LINE-PREFIX and TEXT.
The whitespace that was there goes back after TEXT, so the file's
spacing before the next headline survives -- widened to a blank line if
BLANK-AFTER and it held none.  Point ends after TEXT."
  (goto-char end)
  (skip-chars-backward " \t\n")
  (let ((trailing (delete-and-extract-region (point) end)))
    (insert first-line-prefix text)
    (save-excursion
      (insert (cond ((and blank-after (< (cl-count ?\n trailing) 2)) "\n\n")
                    ((string-empty-p trailing) "\n")
                    (t trailing))))))

(defun mbork-discussion--append-entry (thread)
  "Append a fresh entry at the end of THREAD's body; leave point in it.
The first entry of a thread sits directly under its headline or link;
later ones are separated by exactly one blank line."
  (goto-char thread)
  (let ((first (null (mbork-discussion--last-entry-author))))
    (mbork-discussion--insert-at-end (mbork-discussion--body-end)
                                     (if first "\n" "\n\n")
                                     (mbork-discussion--entry-start))))

(defun mbork-discussion--insert-thread (parent title link)
  "Insert a TO-CLAUDE thread TITLE as the last child of PARENT.
It is one level below PARENT, followed by LINK when non-nil.  Exactly one
blank line precedes the headline, and one follows the new entry.  Leaves
point after its timestamp."
  (goto-char parent)
  (let* ((level (1+ (org-current-level)))
         (end (save-excursion (org-end-of-subtree t t) (point))))
    (mbork-discussion--insert-at-end
     end
     "\n\n"
     (concat (make-string level ?*) " TO-CLAUDE " title "\n"
             (if link (concat "   " link "\n") "")
             (mbork-discussion--entry-start))
     t)))

;;;; Link building

(defun mbork-discussion--search-re (string)
  "The regexp Org's plain-text link search uses for STRING.
Its words, separated by any run of whitespace; `org-link-search' matches
it ignoring case."
  (mapconcat #'regexp-quote (split-string string) "\\(?:[ \t\n]+\\)"))

(defun mbork-discussion--count (string)
  "Occurrences of STRING in the buffer, matched as Org's link search does.
Ignoring case, and with any run of whitespace between its words, so that
a string counted as unique is one Org cannot resolve elsewhere."
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search t))
      (how-many (mbork-discussion--search-re string)))))

(defun mbork-discussion--count-in-file (string file)
  (with-temp-buffer
    (insert-file-contents file)
    (mbork-discussion--count string)))

(defun mbork-discussion--custom-id-count (id file)
  "How many headlines in FILE have the CUSTOM_ID property ID."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (let ((case-fold-search t))
      (how-many (format "^[ \t]*:CUSTOM_ID:[ \t]+%s[ \t]*$" (regexp-quote id))))))

(defun mbork-discussion--usable-search-p (s)
  "Non-nil when Org reads S as plain text to search for.
A leading *, #, ( or / means a headline, custom id, coderef or regexp,
and all digits means a line number."
  (and s (not (string-empty-p s))
       (not (string-match-p "\\`[*#(/]" s))
       (not (string-match-p "\\`[0-9]+\\'" s))))

(defun mbork-discussion--search-string ()
  "A search string for point in the current buffer, occurring exactly once.
Tries the active region's first line, the enclosing definition, then the
current line, and falls back to a line number: precise-and-rotting beats
wrong."
  (let* ((defun-name (save-excursion
                       ;; python.el finds no defun from a blank line
                       (when (looking-at-p "[ \t]*$")
                         (skip-chars-backward " \t\n"))
                       (ignore-errors (add-log-current-defun))))
         (short (and defun-name (car (last (split-string defun-name "\\.")))))
         (candidates
          (list (and (use-region-p)
                     (save-excursion
                       (goto-char (region-beginning))
                       (string-trim (thing-at-point 'line t))))
                (and short (concat "def " short "("))
                (and short (concat "class " short))
                (string-trim (thing-at-point 'line t)))))
    (or (seq-find (lambda (s)
                    (and (mbork-discussion--usable-search-p s)
                         (= 1 (mbork-discussion--count s))))
                  candidates)
        (number-to-string (line-number-at-pos)))))

(defun mbork-discussion--make-link (file search discussion-file)
  "An Org link to FILE, relative to DISCUSSION-FILE, searching for SEARCH."
  (org-link-make-string
   (concat "file:"
           (file-relative-name file (file-name-directory discussion-file))
           (if (string-empty-p search) "" (concat "::" search)))))

(defun mbork-discussion--read-link (discussion-file)
  "Prompt for a file and a unique search string; return a link or nil.
The link is relative to DISCUSSION-FILE, and the prompt starts at the root
of its repository (outside one, in the directory above it)."
  (let* ((root (or (locate-dominating-file discussion-file ".git")
                   (file-name-directory
                    (directory-file-name
                     (file-name-directory discussion-file)))))
         (file (read-file-name "Link to file (none: RET): " root "")))
    (unless (or (string-empty-p file) (file-directory-p file))
      (let (search done)
        (while (not done)
          (setq search (read-string
                        "Search string (empty: whole file, digits: line): "
                        search))
          (let ((n (and (mbork-discussion--usable-search-p search)
                        (mbork-discussion--count-in-file search file))))
            (if (or (null n) (= n 1))
                (setq done t)
              (message "Occurs %d times in %s; it must be unique" n
                       (file-name-nondirectory file))
              (sit-for 1.5))))
        (mbork-discussion--make-link file search discussion-file)))))

;;;; Commands: threads

;;;###autoload
(defun mbork-discussion-reply (&optional no-flip)
  "Append an entry to the thread at point and flip it to TO-CLAUDE.
With prefix argument NO-FLIP, leave the keyword alone."
  (interactive "P")
  (mbork-discussion--require-buffer)
  (let ((thread (or (mbork-discussion--thread-at-point)
                    (user-error "Not inside a thread"))))
    (unless no-flip
      (mbork-discussion--set-keyword thread "TO-CLAUDE"))
    (org-with-point-at thread (org-fold-show-subtree))
    (mbork-discussion--append-entry thread)))

;;;###autoload
(defun mbork-discussion-close-thread (&optional force)
  "Set the thread at point to CLOSED, writing nothing.
Refuse when the last entry is yours (reply instead) or when the thread is
in TO-CLAUDE although claude spoke last (a missed flip).  With prefix
argument FORCE, close anyway."
  (interactive "P")
  (mbork-discussion--require-buffer)
  (let* ((thread (or (mbork-discussion--thread-at-point)
                     (user-error "Not inside a thread")))
         (keyword (org-with-point-at thread (org-get-todo-state)))
         (author (org-with-point-at thread
                   (mbork-discussion--last-entry-author))))
    (cond
     ((equal keyword "CLOSED") (message "Already closed"))
     ((and (not force) (equal author mbork-discussion-user-name))
      (user-error "The last entry is yours -- reply instead, or C-u to close"))
     ((and (not force) (equal keyword "TO-CLAUDE")
           (equal author mbork-discussion-peer-name))
      (user-error "TO-CLAUDE but claude spoke last -- a missed flip; C-u to close"))
     (t (mbork-discussion--set-keyword thread "CLOSED")
        (org-with-point-at thread (org-fold-hide-subtree))))))

;;;###autoload
(defun mbork-discussion-agree ()
  "Set the thread at point to AGREED, writing nothing: go ahead as proposed.
claude does the work on the next /ping-pong, says what it changed and
hands the thread back.  Refuses when the last entry is yours, or when
claude has not spoken last."
  (interactive)
  (mbork-discussion--require-buffer)
  (let* ((thread (or (mbork-discussion--thread-at-point)
                     (user-error "Not inside a thread")))
         (author (org-with-point-at thread
                   (mbork-discussion--last-entry-author))))
    (unless (equal author mbork-discussion-peer-name)
      (user-error "%s has not spoken last: nothing to agree to"
                  mbork-discussion-peer-name))
    (mbork-discussion--set-keyword thread "AGREED")
    (message "AGREED: %s" (mbork-discussion--headline-text thread))))

;;;; Commands: asking

(defun mbork-discussion--ask-parent ()
  "The headline a new thread asked at point goes under.
The headline at point, or the parent of the thread point is in: threads
do not nest inside threads."
  (save-excursion
    (unless (ignore-errors (org-back-to-heading t) t)
      (user-error "Not under a headline"))
    (let ((thread (mbork-discussion--thread-at-point)))
      (when thread
        (goto-char thread)
        (unless (org-up-heading-safe)
          (user-error "This thread has no parent headline"))))
    (point-marker)))

(defun mbork-discussion--ask-in-file (with-link)
  "Start a TO-CLAUDE thread in this discussion file, where point is.
The workflow's :ask when it has one; else under the headline at point,
or, inside a thread, under that thread's parent.  WITH-LINK non-nil:
also prompt for a link into a source file."
  (let ((ask (plist-get (mbork-discussion--workflow) :ask)))
    (if ask
        (funcall ask with-link)
      (let* ((parent (mbork-discussion--ask-parent))
             (title (read-string "Question title: "))
             (link (and with-link (mbork-discussion--read-link buffer-file-name))))
        (mbork-discussion--insert-thread parent title link)))))

(defun mbork-discussion--headline-choices ()
  "The headlines of the current buffer that are not threads.
As (OUTLINE-PATH . MARKER), in file order."
  (mapcar (lambda (marker)
            (cons (org-with-point-at marker
                    (string-join (org-get-outline-path t t) " / "))
                  marker))
          (mbork-discussion--map-headlines
           (lambda () (not (mbork-discussion--thread-p))))))

(defun mbork-discussion--by-mtime (files)
  "FILES, most recently modified first."
  (sort (copy-sequence files)
        (lambda (a b)
          (time-less-p (file-attribute-modification-time (file-attributes b))
                       (file-attribute-modification-time (file-attributes a))))))

(defvar mbork-discussion-workflows)     ; Defined under Workflows, below.

(defun mbork-discussion--first-file (files source line)
  "FILES, with the one a workflow's :ask-first names for SOURCE:LINE first.
The rest keep their order."
  (let ((first (seq-some (lambda (w)
                           (let ((fn (plist-get w :ask-first)))
                             (and fn (funcall fn source line))))
                         mbork-discussion-workflows)))
    (if (and first (member first files))
        (cons first (remove first files))
      files)))

(defun mbork-discussion--ask-from-source ()
  "From a source buffer, start a TO-CLAUDE thread about point.
Prompt for the discussion file -- the one a workflow's :ask-first names,
else the most recently changed one, first -- and then, through the
file's workflow :ask-here if it has one, for the headline the thread
goes under; the thread links back to point."
  (let* ((dir (or (mbork-discussion--private-dir)
                  (user-error "No %s above %s" mbork-discussion-private-dir
                              default-directory)))
         (source buffer-file-name)
         (line (line-number-at-pos))
         (files (mbork-discussion--first-file
                 (mbork-discussion--by-mtime (mbork-discussion--files dir))
                 source line))
         (names (mapcar (lambda (file) (file-relative-name file dir)) files))
         (file (expand-file-name
                (if names
                    (completing-read "Discussion file: " names nil t nil nil (car names))
                  (user-error "No discussion file under %s" dir))
                dir))
         (search (mbork-discussion--search-string))
         (buffer (find-file-noselect file)))
    (deactivate-mark)
    (with-current-buffer buffer
      (let ((link (mbork-discussion--make-link source search file))
            (ask-here (plist-get (mbork-discussion--workflow) :ask-here)))
        (if ask-here
            (funcall ask-here source line link)
          (let* ((choices (or (mbork-discussion--headline-choices)
                              (user-error "No headline in %s" file)))
                 (parent (cdr (assoc (completing-read "Thread goes under: "
                                                      choices nil t)
                                     choices)))
                 (title (read-string "Question title: ")))
            (pop-to-buffer buffer)
            (mbork-discussion--insert-thread parent title link)))))))

;;;###autoload
(defun mbork-discussion-ask (&optional with-link)
  "Start a TO-CLAUDE thread, prompting for its title.
In a discussion file, under the headline at point (inside a thread, under
its parent), or where the file's workflow puts it; with prefix argument
WITH-LINK, also prompt for a link into a source file.  From any other
file below the private directory, a thread about point: prompt for the
discussion file and the headline, and link back to point."
  (interactive "P")
  (cond ((mbork-discussion-buffer-p)
         (mbork-discussion--ask-in-file with-link))
        ((mbork-discussion--ask-from-source-p)
         (mbork-discussion--ask-from-source))
        (t (user-error "Not in a file below a %s" mbork-discussion-private-dir))))

(defun mbork-discussion--ask-from-source-p ()
  "Non-nil in a file buffer below a private directory, not a discussion file."
  (and buffer-file-name
       (not (mbork-discussion-buffer-p))
       (mbork-discussion--private-dir-p)))

(defun mbork-discussion--ask-p ()
  "Non-nil where `mbork-discussion-ask' has something to do."
  (or (mbork-discussion-buffer-p) (mbork-discussion--ask-from-source-p)))

;;;; Commands: hand-off

(defun mbork-discussion--thread-states ()
  "Every thread, as (MARKER KEYWORD LAST-AUTHOR), in file order."
  (mapcar (lambda (thread)
            (org-with-point-at thread
              (list thread (org-get-todo-state)
                    (mbork-discussion--last-entry-author))))
          (mbork-discussion--map-headlines #'mbork-discussion--thread-p)))

(defun mbork-discussion--slip (keyword author)
  "How a thread in KEYWORD whose last entry is AUTHOR's slipped, or nil.
A slip is a keyword that disagrees with the last entry: mbork's entry on
TO-MBORK or CLOSED, claude's on TO-CLAUDE."
  (cond ((and (member keyword '("TO-MBORK" "CLOSED"))
              (equal author mbork-discussion-user-name))
         (format "yours, on %s" keyword))
        ((and (equal keyword "TO-CLAUDE")
              (equal author mbork-discussion-peer-name))
         "claude's, on TO-CLAUDE")))

(defun mbork-discussion--slips ()
  "Headlines of threads whose keyword disagrees with their last entry."
  (delq nil
        (mapcar (pcase-lambda (`(,thread ,keyword ,author))
                  (let ((slip (mbork-discussion--slip keyword author)))
                    (when slip
                      (format "%s (last entry %s)"
                              (mbork-discussion--headline-text thread) slip))))
                (mbork-discussion--thread-states))))

(defconst mbork-discussion-hand-off "/ping-pong"
  "What `mbork-discussion-ping-pong' copies before the file name.
The command of the ping-pong launcher skill, so that pasting the copy
always loads the rules.  Claude Code runs it only at the start of a message.")

(defun mbork-discussion--repo-relative (file)
  "FILE relative to the root of its git repository.
Outside a repository, FILE abbreviated, so it still names one file."
  (let ((root (locate-dominating-file file ".git")))
    (if root
        (file-relative-name file root)
      (abbreviate-file-name file))))

(defun mbork-discussion--ping-pong (buffer)
  "Save BUFFER, report what claude will find there, copy \"/ping-pong FILE\".
FILE is BUFFER's file relative to its repository root, which is where
claude runs, so the hand-off names the file to answer in.  Reports the
TO-CLAUDE count, anything else the workflow says waits on claude, and any
state slips.  With nothing waiting, copy it anyway -- the message may ask
claude something else -- but ding and say so: it may be a forgotten flip."
  (with-current-buffer buffer
    (save-buffer)
    (let* ((threads (+ (length (mbork-discussion--threads "TO-CLAUDE"))
                       (length (mbork-discussion--threads "AGREED"))))
           (others (length (mbork-discussion--claude-waiting)))
           (count (+ threads others))
           (what (if (zerop others)
                     (format "%d in TO-CLAUDE or AGREED" threads)
                   (format "%d in TO-CLAUDE or AGREED, %d more waiting"
                           threads others)))
           (slips (mbork-discussion--slips))
           (slips-text (if slips (concat "Slips: " (string-join slips "; ")) ""))
           (hand-off (concat mbork-discussion-hand-off " "
                             (mbork-discussion--repo-relative buffer-file-name))))
      (kill-new hand-off)
      (if (zerop count)
          (progn (ding)
                 (message "Copied \"%s\", but NOTHING waits on claude -- a forgotten flip?  %s"
                          hand-off slips-text))
        (message "Copied \"%s\": %s.  %s" hand-off what slips-text)))))

;;;###autoload
(defun mbork-discussion-ping-pong ()
  "Hand the current discussion file over to claude.
See `mbork-discussion--ping-pong'."
  (interactive)
  (mbork-discussion--require-buffer)
  (mbork-discussion--ping-pong (current-buffer)))

;;;; Findings: plumbing for checks

(defvar mbork-discussion--findings nil
  "Findings collected by a check, as (LINE SEVERITY MESSAGE), newest first.")

(defun mbork-discussion--report (pos severity format-string &rest args)
  "Record a finding at POS.  SEVERITY is `error', `warning' or `info'."
  (push (list (line-number-at-pos pos t) severity
              (apply #'format format-string args))
        mbork-discussion--findings))

(defun mbork-discussion--collect (file check)
  "Run CHECK in a buffer visiting FILE; return its findings, sorted by line."
  (with-current-buffer (find-file-noselect file)
    (let ((mbork-discussion--findings nil))
      (org-with-wide-buffer (funcall check))
      (sort (nreverse mbork-discussion--findings)
            (lambda (a b) (< (car a) (car b)))))))

(defun mbork-discussion--format-finding (file finding)
  "FINDING as a `compilation-mode' line about FILE."
  (pcase-let ((`(,line ,severity ,message) finding))
    (format "%s:%d: %s: %s" file line severity message)))

(defun mbork-discussion--show-findings (buffer-name file findings)
  "Show FINDINGS about FILE in BUFFER-NAME, in `compilation-mode'."
  (with-current-buffer (get-buffer-create buffer-name)
    (let ((inhibit-read-only t))
      (compilation-mode)
      (setq default-directory (file-name-directory file))
      (erase-buffer)
      (dolist (finding findings)
        (insert (mbork-discussion--format-finding
                 (file-name-nondirectory file) finding)
                "\n"))
      (goto-char (point-min))))
  (display-buffer buffer-name))

(defun mbork-discussion--locked-p (file)
  "Non-nil when FILE has an Emacs lock or autosave file next to it.
Either means a buffer visiting FILE has unsaved changes, so FILE on disk
is stale."
  (let ((dir (file-name-directory (expand-file-name file)))
        (name (file-name-nondirectory file)))
    (seq-some (lambda (other)
                (let ((path (expand-file-name other dir)))
                  ;; A lock file is usually a dangling symlink, which
                  ;; `file-exists-p' does not see.
                  (or (file-symlink-p path) (file-exists-p path))))
              (list (concat ".#" name) (concat "#" name "#")))))

(defconst mbork-discussion-locked-message
  "unsaved changes (an Emacs lock or autosave file exists); save it first"
  "What the batch commands say about a file with unsaved changes.")

(defun mbork-discussion--batch (command collect failing clear-message)
  "Check the file named on the command line, for batch COMMAND.
COLLECT is called with the file name and returns the findings.  Print one
finding per line on stdout, or CLEAR-MESSAGE when there are none.  Exit 1
when any finding satisfies FAILING, 0 otherwise.  A file with unsaved
changes in some Emacs is not checked at all: say so and exit 2."
  (let* ((file (or (pop command-line-args-left)
                   (error "Usage: -f %s FILE" command)))
         (findings (if (mbork-discussion--locked-p file)
                       (progn (princ (format "%s: %s\n" file
                                             mbork-discussion-locked-message))
                              (kill-emacs 2))
                     (funcall collect file))))
    (dolist (finding findings)
      (princ (concat (mbork-discussion--format-finding file finding) "\n")))
    (unless findings
      (princ (concat clear-message "\n")))
    (kill-emacs (if (seq-some failing findings) 1 0))))

(defun mbork-discussion--file-lines (file)
  "The lines of FILE, as a vector; a final newline ends the last line."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((lines (split-string (buffer-string) "\n")))
      (vconcat (if (and lines (string-empty-p (car (last lines))))
                   (butlast lines)
                 lines)))))

(defun mbork-discussion--blank-lines-before (pos)
  "Number of blank lines directly above the line at POS."
  (save-excursion
    (goto-char pos)
    (let ((n 0))
      (while (and (zerop (forward-line -1)) (looking-at-p "[ \t]*$"))
        (setq n (1+ n)))
      n)))

;;;; Lint

(defun mbork-discussion--lint-links ()
  "Every link: not in a headline; its file exists; its search is unique."
  (goto-char (point-min))
  (while (re-search-forward org-link-bracket-re nil t)
    (let* ((pos (match-beginning 0))
           (raw (match-string-no-properties 1))
           (parsed (mbork-discussion--parse-file-link raw))
           (file (car parsed))
           (search (cdr parsed)))
      (when (save-excursion (goto-char pos) (org-at-heading-p))
        (mbork-discussion--report pos 'error "link inside a headline"))
      (cond
       ((null parsed))
       ((file-directory-p file)
        (mbork-discussion--report pos 'error "link to a directory: %s" file))
       ((not (file-readable-p file))
        (mbork-discussion--report pos 'error "link to a missing file: %s" file))
       ((or (null search) (string-empty-p search)))
       ((string-match-p "\\`[0-9]+\\'" search)
        (let ((line (string-to-number search))
              (count (length (mbork-discussion--file-lines file))))
          (cond ((< line 1)
                 (mbork-discussion--report pos 'error "line %s: lines start at 1" search))
                ((> line count)
                 (mbork-discussion--report pos 'error "line %s is past the end of %s (%d lines)"
                                           search (file-name-nondirectory file) count)))))
       ((string-prefix-p "#" search)
        (let* ((id (substring search 1))
               (n (mbork-discussion--custom-id-count id file)))
          (cond ((zerop n)
                 (mbork-discussion--report pos 'error "no CUSTOM_ID %s in %s"
                                           id (file-name-nondirectory file)))
                ((> n 1)
                 (mbork-discussion--report pos 'error "CUSTOM_ID %s not unique in %s (%d)"
                                           id (file-name-nondirectory file) n)))))
       ((not (mbork-discussion--usable-search-p search))
        (mbork-discussion--report
         pos 'warning "search %S not checked: Org reads it as a headline, id, coderef or regexp"
         search))
       (t (let ((n (mbork-discussion--count-in-file search file)))
            (cond ((zerop n)
                   (mbork-discussion--report pos 'error "%S not found in %s"
                                             search (file-name-nondirectory file)))
                  ((> n 1)
                   (mbork-discussion--report pos 'error "%S not unique in %s (%d matches)"
                                             search (file-name-nondirectory file)
                                             n)))))))))

(defun mbork-discussion--stamp-problem (stamp)
  "Why STAMP, matching `mbork-discussion-stamp-re', is not a real time, or nil.
An impossible date or time, or a day name that is not the date's: the
mark of a stamp written from memory rather than taken from `date'."
  (when (string-match (concat "\\`\\[\\([0-9]+\\)-\\([0-9]+\\)-\\([0-9]+\\)"
                              " \\([A-Za-z]+\\) \\([0-9]+\\):\\([0-9]+\\)\\]\\'")
                      stamp)
    (let* ((n (lambda (i) (string-to-number (match-string i stamp))))
           (year (funcall n 1)) (month (funcall n 2)) (day (funcall n 3))
           (day-name (match-string 4 stamp))
           (hour (funcall n 5)) (minute (funcall n 6)))
      (cond
       ((or (> hour 23) (> minute 59)) "no such time")
       ((not (and (<= 1 month 12) (<= 1 day (date-days-in-month year month))))
        "no such date")
       ((not (equal day-name
                    (let ((system-time-locale "C"))
                      (format-time-string
                       "%a" (encode-time (list 0 0 12 day month year))))))
        (format "%d-%02d-%02d is not a %s" year month day day-name))))))

(defun mbork-discussion--lint-entries ()
  "Entry shape: column 0, known author, real stamp, blank lines between.
Also every thread headline: one blank line above it, and its link or its
first entry on the line below it."
  (goto-char (point-min))
  (while (re-search-forward "^[ \t]+- [[:alpha:]]+ ?\\[[0-9]" nil t)
    (mbork-discussion--report (match-beginning 0) 'error
                              "indented entry: the dash goes in column 0"))
  (goto-char (point-min))
  (while (re-search-forward mbork-discussion-entry-re nil t)
    (let ((pos (match-beginning 0))
          (who (match-string-no-properties 1)))
      (unless (member who (list mbork-discussion-user-name
                                mbork-discussion-peer-name))
        (mbork-discussion--report pos 'error "entry by %S: must be %s or %s" who
                                  mbork-discussion-user-name
                                  mbork-discussion-peer-name))
      (save-excursion
        (goto-char pos)
        (if (not (looking-at (concat "- [[:alpha:]]+ \\(" mbork-discussion-stamp-re "\\)")))
            (mbork-discussion--report
             pos 'error "not \"- <author> [YYYY-MM-DD Day HH:MM]\": one space each side")
          (let* ((stamp (match-string-no-properties 1))
                 (problem (mbork-discussion--stamp-problem stamp)))
            (when problem
              (mbork-discussion--report pos 'error "stamp %s: %s" stamp problem)))))))
  (dolist (thread (mbork-discussion--map-headlines
                   #'mbork-discussion--thread-p))
    (let ((blanks (mbork-discussion--blank-lines-before thread)))
      (unless (= blanks 1)
        (mbork-discussion--report thread 'error
                                  "%d blank lines above this thread, not 1" blanks)))
    (goto-char thread)
    (forward-line 1)
    (unless (or (looking-at-p mbork-discussion-entry-re)
                (looking-at-p (concat "[ \t]*" org-link-bracket-re "[ \t]*$")))
      (mbork-discussion--report (point) 'error
                                "below a thread headline: its link or its first entry"))
    (goto-char thread)
    (let ((end (mbork-discussion--body-end)) (first t))
      (forward-line 1)
      (while (re-search-forward mbork-discussion-entry-re end t)
        (let ((blanks (mbork-discussion--blank-lines-before
                       (match-beginning 0))))
          (cond ((and first (> blanks 0))
                 (mbork-discussion--report (match-beginning 0) 'error
                                           "blank line before a thread's first entry"))
                ((and (not first) (/= blanks 1))
                 (mbork-discussion--report (match-beginning 0) 'error
                                           "%d blank lines before this entry, not 1"
                                           blanks))))
        (setq first nil)))))

(defconst mbork-discussion-todo-line-re "^#\\+\\(?:SEQ_\\|TYP_\\)?TODO:"
  "The start of a line declaring TODO keywords; Org reads it in any case.")

(defun mbork-discussion--lint-setup (&rest sequences)
  "SEQUENCES and the thread keywords are declared under `* Org setup'.
Each of SEQUENCES is a list of keywords that one #+TODO: line must hold;
they are checked before the thread keywords."
  (let ((setup (mbork-discussion--section "Org setup")))
    (if (null setup)
        (mbork-discussion--report (point-min) 'error "no `* Org setup' section")
      (let ((text (org-with-point-at setup
                    (buffer-substring-no-properties
                     (point) (save-excursion (org-end-of-subtree t t) (point))))))
        (dolist (keywords (append sequences
                                  (list mbork-discussion-thread-keywords)))
          (unless (seq-some
                   (lambda (line)
                     (let ((case-fold-search t))
                       (and (string-match-p mbork-discussion-todo-line-re line)
                            (let ((case-fold-search nil))
                              (seq-every-p
                               (lambda (k)
                                 (string-match-p
                                  (format "[ \t]%s\\(?:[ \t(]\\|$\\)" (regexp-quote k))
                                  line))
                               keywords)))))
                   (split-string text "\n"))
            (mbork-discussion--report setup 'error
                                      "no #+TODO: line declaring %s"
                                      (string-join keywords " "))))))))

(defun mbork-discussion--lint-sections (&rest titles)
  "Report each of TITLES that names no top-level section.
`How this file works' is always required; a title that is the
general-discussion section is found under its old names too."
  (dolist (title (cons "How this file works" titles))
    (unless (if (mbork-discussion--general-section-p title)
                (mbork-discussion--general-section)
              (mbork-discussion--section title))
      (mbork-discussion--report (point-min) 'error "no `* %s' section" title))))

(defun mbork-discussion--tags-aligned-p ()
  "Non-nil when the tags of the headline at point sit where alignment puts them.
That is, ending in column (- `mbork-discussion-tags-column'), or one space
after the title when it is too long for that.  Spaces only, no tabs."
  (save-excursion
    (beginning-of-line)
    (or (not (looking-at "^\\(.*?\\S-\\)\\([ \t]+\\)\\(:[[:alnum:]_@#%:]+:\\)[ \t]*$"))
        (let* ((title-end (length (match-string 1)))
               (gap (match-string 2))
               (tags (length (match-string 3)))
               (column (- mbork-discussion-tags-column)))
          (and (not (string-search "\t" gap))
               (= (length gap) (max 1 (- column title-end tags))))))))

(defun mbork-discussion--lint-tags ()
  "Warn about every headline whose tags are not aligned."
  (dolist (headline (mbork-discussion--map-headlines
                     (lambda () (not (mbork-discussion--tags-aligned-p)))))
    (mbork-discussion--report headline 'warning
                              "tags not aligned at column %d; run mbork-discussion-format-batch"
                              (- mbork-discussion-tags-column))))

(defun mbork-discussion--lint ()
  "The checks every discussion file shares."
  (mbork-discussion--lint-sections)
  (mbork-discussion--lint-tags)
  (mbork-discussion--lint-links)
  (mbork-discussion--lint-entries)
  (mbork-discussion--lint-setup))

;;;###autoload
(defun mbork-discussion-lint ()
  "Check the shape of the current discussion file; list findings in a buffer.
The checks are those of the file's workflow, if one claims it, else the
shared ones."
  (interactive)
  (mbork-discussion--check :lint #'mbork-discussion--lint
                           "*review lint*" "Lint: clean"))

;;;###autoload
(defun mbork-discussion-lint-batch ()
  "Lint the file named on the command line; one finding per line on stdout.
Exit 1 when there is any error, 0 otherwise (warnings included).  No lint
ever changes the file: fixing is `mbork-discussion-format-batch' or by hand."
  (mbork-discussion--batch 'mbork-discussion-lint-batch
                           (lambda (file)
                             (mbork-discussion--collect file
                                                        #'mbork-discussion--lint))
                           (lambda (f) (eq (nth 1 f) 'error))
                           "Lint: clean"))

;;;; Format

;;;###autoload
(defun mbork-discussion-format-batch ()
  "Format the discussion file named on the command line, in place.
It changes exactly one thing: it aligns the tags of every headline so
that they end in column (- `mbork-discussion-tags-column'), or sit one
space after a title too long for that -- whitespace inside headlines,
nothing else, never an entry or any other text.  Prints how many
headlines changed.  A file with unsaved changes in some Emacs is left
alone: say so and exit 2."
  (let ((file (or (pop command-line-args-left)
                  (error "Usage: -f mbork-discussion-format-batch FILE"))))
    (when (mbork-discussion--locked-p file)
      (princ (format "%s: %s\n" file mbork-discussion-locked-message))
      (kill-emacs 2))
    (with-current-buffer (find-file-noselect file)
      (let* ((org-tags-column mbork-discussion-tags-column)
             (before (length (mbork-discussion--map-headlines
                              (lambda () (not (mbork-discussion--tags-aligned-p)))))))
        (org-with-wide-buffer (org-align-tags t))
        (when (buffer-modified-p)
          (save-buffer))
        (princ (format "Formatted: %d headline(s) re-aligned\n" before))))
    (kill-emacs 0)))

;;;; State

(defun mbork-discussion--state ()
  "Report the threads that are not settled.
A thread in TO-CLAUDE or AGREED, and a thread whose last entry is mbork's,
whatever its keyword says."
  (pcase-dolist (`(,thread ,keyword ,author) (mbork-discussion--thread-states))
    (cond ((member keyword '("TO-CLAUDE" "AGREED"))
           (mbork-discussion--report thread 'info "%s: %s" keyword
                                     (mbork-discussion--headline-text thread)))
          ((equal author mbork-discussion-user-name)
           (mbork-discussion--report thread 'info "last entry is yours (%s): %s"
                                     keyword
                                     (mbork-discussion--headline-text thread))))))

;;;###autoload
(defun mbork-discussion-state-batch ()
  "Report unsettled threads in the file named on the command line.
One per line on stdout, or \"Threads: all settled\".  Exit 1 when there is
any, 0 when clear."
  (mbork-discussion--batch 'mbork-discussion-state-batch
                           (lambda (file)
                             (mbork-discussion--collect file
                                                        #'mbork-discussion--state))
                           #'identity
                           "Threads: all settled"))

;;;###autoload
(defun mbork-discussion-state ()
  "List what is not settled in the current discussion file.
The checks are those of the file's workflow, if one claims it, else the
thread check alone."
  (interactive)
  (mbork-discussion--check :state #'mbork-discussion--state
                           "*review state*" "Settled"))

;;;; Workflows

(defvar mbork-discussion-workflows nil
  "Workflows built on discussion files, as plists, latest registered first.
See `mbork-discussion-register-workflow' for the keys.")

(defun mbork-discussion-register-workflow (&rest workflow)
  "Register WORKFLOW, a plist, replacing any earlier one with its :name.
Keys:
  :name     a string naming the workflow;
  :file-p   a function, called in a buffer, non-nil when the buffer
            visits this workflow's discussion file;
  :lint     a check for the file, run by `mbork-discussion--collect';
  :state    a check listing what is not settled in the file;
  :claude-waiting
            a function, called in the file's buffer, returning the items
            besides TO-CLAUDE threads that wait on claude, as
            (MARKER . LABEL) -- a blind review's FIX findings, say;
  :mbork-waiting
            a list of the keywords that, in this workflow's files, mark
            items waiting on mbork besides TO-MBORK threads -- listed by
            `mbork-discussion-agenda';
  :menu     a list of transient columns (vectors) for the review menu,
            each with its own :if predicate;
  :across   a list of transient suffixes for the menu's `Across files'
            column -- commands that work anywhere in the repository;
  :next     a function of BACKWARD and the raw prefix ARG that moves to
            the next (previous) thing to read in the workflow's file --
            what `mbork-discussion-next' does there;
  :next-p   a function, called in any buffer, non-nil when :next also
            applies there although the buffer is not the workflow's file
            (a source file under review, say);
  :ask      a function of WITH-LINK, called in the workflow's file, that
            starts a thread where point is -- what `mbork-discussion-ask'
            does there; WITH-LINK non-nil: also prompt for a link;
  :ask-here a function of SOURCE, LINE and LINK, called in the
            workflow's file, that prompts for where a thread about line
            LINE of file SOURCE goes and starts it; LINK leads back
            there, relative to the workflow's file;
  :ask-first
            a function of SOURCE and LINE, called in the source buffer,
            returning the workflow's file when a thread about that line
            most likely goes there, else nil -- offered first when
            asking from a source buffer;
  :help     text for `mbork-discussion-help'.
Rebuilds the review menu."
  (setq mbork-discussion-workflows
        (cons workflow
              (seq-remove (lambda (w) (equal (plist-get w :name)
                                             (plist-get workflow :name)))
                          mbork-discussion-workflows)))
  (mbork-discussion--define-dispatch))

(defun mbork-discussion--workflow ()
  "The registered workflow whose file the current buffer visits, or nil."
  (seq-find (lambda (w) (funcall (plist-get w :file-p)))
            mbork-discussion-workflows))

(defun mbork-discussion--claude-waiting ()
  "Items besides TO-CLAUDE threads waiting on claude here, as (MARKER . LABEL).
Asked of the current buffer's workflow; nil when it has none."
  (let ((fn (plist-get (mbork-discussion--workflow) :claude-waiting)))
    (and fn (funcall fn))))

(defun mbork-discussion--check (key default buffer-name clear-message)
  "Run the current file's workflow check KEY, or DEFAULT; show the findings.
Findings go to BUFFER-NAME; with none, echo CLEAR-MESSAGE."
  (mbork-discussion--require-buffer)
  (let* ((check (or (plist-get (mbork-discussion--workflow) key) default))
         (file buffer-file-name)
         (findings (mbork-discussion--collect file check)))
    (if findings
        (mbork-discussion--show-findings buffer-name file findings)
      (message "%s" clear-message))))

;;;; Reading: next and previous

(defun mbork-discussion--next-workflow ()
  "The workflow whose :next applies in the current buffer, or nil.
The one whose file this is, else one whose :next-p says it applies here."
  (or (let ((w (mbork-discussion--workflow)))
        (and w (plist-get w :next) w))
      (seq-find (lambda (w)
                  (and (plist-get w :next)
                       (plist-get w :next-p)
                       (funcall (plist-get w :next-p))))
                mbork-discussion-workflows)))

(defun mbork-discussion--next-p ()
  "Non-nil where `mbork-discussion-next' has something to do."
  (or (mbork-discussion-buffer-p) (mbork-discussion--next-workflow)))

(defun mbork-discussion--goto-next (backward arg)
  "Move to the next (previous, if BACKWARD) thing to read; ARG is the prefix.
The workflow's own :next where one applies; else, in a discussion file,
the next TO-MBORK thread."
  (let ((workflow (mbork-discussion--next-workflow)))
    (if workflow
        (funcall (plist-get workflow :next) backward arg)
      (mbork-discussion--require-buffer)
      (let ((thread (mbork-discussion--pick (mbork-discussion--threads "TO-MBORK")
                                            (point) backward)))
        (if thread
            (mbork-discussion--open-thread thread)
          (message "No TO-MBORK threads"))))))

;;;###autoload
(defun mbork-discussion-next (&optional arg)
  "Go to the next thing to read: an unread answer (TO-MBORK) and whatever
else the file's workflow adds, such as a review's next item or finding.
ARG is passed to the workflow; see its help."
  (interactive "P")
  (mbork-discussion--goto-next nil arg))

;;;###autoload
(defun mbork-discussion-prev (&optional arg)
  "Like `mbork-discussion-next', backwards."
  (interactive "P")
  (mbork-discussion--goto-next t arg))

;;;; Across files

(defun mbork-discussion--private-dir ()
  "The private directory above `default-directory', absolute, or nil."
  (let ((root (locate-dominating-file default-directory
                                      mbork-discussion-private-dir)))
    (and root (file-name-as-directory
               (expand-file-name mbork-discussion-private-dir root)))))

(defun mbork-discussion--private-dir-p ()
  "Non-nil when a private directory exists above `default-directory'."
  (and (mbork-discussion--private-dir) t))

(defun mbork-discussion--files (&optional dir)
  "Discussion files under DIR, the repository's private directory by default.
Every Org file that declares the thread keywords, archives included."
  (let ((dir (or dir
                 (mbork-discussion--private-dir)
                 (user-error "No %s above %s" mbork-discussion-private-dir
                             default-directory))))
    (seq-filter (lambda (file)
                  (and (file-regular-p file)
                       (not (string-prefix-p ".#" (file-name-nondirectory file)))
                       (with-temp-buffer
                         (insert-file-contents file)
                         (let ((case-fold-search t))
                           (re-search-forward
                            (concat mbork-discussion-todo-line-re ".*TO-CLAUDE")
                            nil t)))))
                (directory-files-recursively dir "\\.org\\'"))))

;;;###autoload
(defun mbork-discussion-live-batch ()
  "Report unsettled threads in every discussion file under DIR.
DIR is named on the command line, normally the private directory.  A
thread is unsettled when it is in TO-CLAUDE or its last entry is mbork's,
whatever its keyword says -- so state slips are listed too.  Anything else
a file's workflow says waits on claude is listed as well; load the workflow
files first for that.  One line per item, the file relative to DIR, or
\"Threads: all settled\".  A file with
unsaved changes is skipped, and named.  Exit 1 when there is anything to
report, 0 when clear."
  (let* ((dir (file-name-as-directory
               (expand-file-name
                (or (pop command-line-args-left)
                    (error "Usage: -f mbork-discussion-live-batch DIR")))))
         (any nil))
    (dolist (file (mbork-discussion--files dir))
      (if (mbork-discussion--locked-p file)
          (progn (setq any t)
                 (princ (format "%s: skipped: %s\n" (file-relative-name file dir)
                                mbork-discussion-locked-message)))
        (dolist (finding (mbork-discussion--collect
                          file
                          (lambda ()
                            (mbork-discussion--state)
                            (pcase-dolist (`(,marker . ,label)
                                           (mbork-discussion--claude-waiting))
                              (mbork-discussion--report marker 'info "%s" label)))))
          (setq any t)
          (princ (concat (mbork-discussion--format-finding
                          (file-relative-name file dir) finding)
                         "\n")))))
    (unless any
      (princ "Threads: all settled\n"))
    (kill-emacs (if any 1 0))))

(defun mbork-discussion--mbork-waiting-keywords ()
  "Every keyword some workflow lists in :mbork-waiting, without repeats."
  (seq-uniq (seq-mapcat (lambda (w) (plist-get w :mbork-waiting))
                        mbork-discussion-workflows)))

(defun mbork-discussion--agenda-skip ()
  "Skip a headline whose keyword waits on mbork only in other workflows' files.
An `org-agenda-skip-function': keep TO-MBORK threads everywhere, and a
headline in a workflow's :mbork-waiting keyword only in that workflow's
file.  Return nil to keep the headline, else where to continue."
  (let ((keyword (org-get-todo-state)))
    (unless (or (equal keyword "TO-MBORK")
                (seq-some (lambda (w)
                            (and (member keyword (plist-get w :mbork-waiting))
                                 (funcall (plist-get w :file-p))))
                          mbork-discussion-workflows))
      (save-excursion (or (outline-next-heading) (point-max))))))

;;;###autoload
(defun mbork-discussion-agenda (&optional to-claude)
  "List what waits on mbork in every discussion file of the repo.
That is, TO-MBORK threads, plus whatever each workflow lists in
:mbork-waiting, in that workflow's files only (a blind review's
undecided and fixed findings, say).  With prefix argument TO-CLAUDE, the
threads waiting on claude instead (TO-CLAUDE and AGREED).  The files are
those under the repository's private directory; refreshing the agenda
with g keeps to them."
  (interactive "P")
  (let* ((keywords (if to-claude
                       '("TO-CLAUDE" "AGREED")
                     (cons "TO-MBORK" (mbork-discussion--mbork-waiting-keywords))))
         (files (mbork-discussion--files))
         (org-agenda-custom-commands
          `(("r" ,(if to-claude "Waiting on claude" "Waiting on mbork")
             todo ,(string-join keywords "|")
             ((org-agenda-files ',files)
              (org-agenda-skip-function
               ',(and (not to-claude) #'mbork-discussion--agenda-skip)))))))
    (org-agenda nil "r")))

;;;; The review menu

;;;###autoload
(defun mbork-discussion-help ()
  "Show what each key of the review menu does."
  (interactive)
  (with-help-window "*review help*"
    (princ "\
Review -- C-c r.  Columns appear only where they apply.  C-u typed inside
the menu reaches the command.

Threads (in any discussion file)
  n  next: the next unread answer (TO-MBORK), or, in a review, what its
     workflow says (below); \"No TO-MBORK threads\" when there is none
  p  previous: the same, backwards
  r  reply in the thread at point and flip it to TO-CLAUDE.
     C-u: do not flip
  y  agree with claude's last entry: AGREED, writing nothing; claude
     does what it proposed on the next /ping-pong and hands it back
  x  close the thread at point.  Refuses when the last entry is yours,
     or on TO-CLAUDE when claude spoke last.  C-u: close anyway
  g  save this file, count TO-CLAUDE, report state slips, copy
     \"/ping-pong <file>\" for claude

Ask
  q  ask: a new TO-CLAUDE thread.  In a discussion file, under the
     headline at point (inside a thread, under its parent; a review may
     choose otherwise, see below).  C-u: also prompt for a link.  From
     a source buffer, a question about point: prompts for the discussion
     file (the most recently changed first, or a review that covers
     point) and the headline it goes under, and links back to point

Across files (anywhere in a repository with a private directory)
  w  an agenda of what waits on you in every discussion file of the
     repo: TO-MBORK threads, and the items a review adds (below).
     C-u: the threads waiting on claude (TO-CLAUDE, AGREED)
  v  visit mbork.local/human-reviews/human-review.org, when it exists
  b  visit the newest blind review, when there is one

Check (in any discussion file, with its workflow's checks)
  l  lint the file's shape and links (errors and warnings)
  s  what is not settled yet: open threads, undecided items
  ?  this help
")
    (dolist (workflow (reverse mbork-discussion-workflows))
      (when (plist-get workflow :help)
        (princ "\n")
        (princ (plist-get workflow :help))))))

(defun mbork-discussion--define-dispatch ()
  "Define `mbork-discussion-dispatch' from the registered workflows.
The shared columns come first and last; each workflow's columns sit
between them, in registration order."
  (let ((columns
         (append
          `(["Threads"
             :if mbork-discussion--next-p
             ("n" "next" mbork-discussion-next)
             ("p" "previous" mbork-discussion-prev)
             ("r" "reply" mbork-discussion-reply :if mbork-discussion-buffer-p)
             ("y" "agree: go ahead" mbork-discussion-agree :if mbork-discussion-buffer-p)
             ("x" "close" mbork-discussion-close-thread :if mbork-discussion-buffer-p)
             ("g" "ping-pong" mbork-discussion-ping-pong :if mbork-discussion-buffer-p)]
            ["Ask"
             ("q" "ask" mbork-discussion-ask :if mbork-discussion--ask-p)]
            ,(vconcat ["Across files"
                       :if mbork-discussion--private-dir-p
                       ("w" "waiting on me" mbork-discussion-agenda)]
                      (seq-mapcat (lambda (w) (plist-get w :across))
                                  (reverse mbork-discussion-workflows))))
          (seq-mapcat (lambda (w) (plist-get w :menu))
                      (reverse mbork-discussion-workflows))
          '(["Check"
             ("l" "lint" mbork-discussion-lint :if mbork-discussion-buffer-p)
             ("s" "state" mbork-discussion-state :if mbork-discussion-buffer-p)
             ("?" "help" mbork-discussion-help)]))))
    (eval `(transient-define-prefix mbork-discussion-dispatch ()
             "Review: threads in any discussion file, plus workflow commands."
             [,@columns])
          t)))

(mbork-discussion--define-dispatch)

;;;; Entry points

(defun mbork-discussion-setup ()
  "Set up the buffer when it visits a discussion file."
  (when (mbork-discussion-buffer-p)
    (auto-fill-mode 1)
    (setq-local fill-column 79)
    (setq-local org-tags-column mbork-discussion-tags-column)
    ;; Sparse trees and link jumps show a match's siblings and the bodies of
    ;; its ancestors (an item's link and Scope), not just a bare path.
    (setq-local org-fold-show-context-detail
                (append '((occur-tree . canonical)
                          (tags-tree . canonical)
                          (link-search . canonical))
                        (default-value 'org-fold-show-context-detail)))))

(add-hook 'org-mode-hook #'mbork-discussion-setup)

(declare-function mbork-discussion-dispatch "mbork-discussion")
(keymap-global-set "C-c r" #'mbork-discussion-dispatch)

(provide 'mbork-discussion)

;;; mbork-discussion.el ends here

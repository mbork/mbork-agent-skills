;;; mbork-tasks.el --- Task tracking in plain Org files  -*- lexical-binding: t; -*-

;;; Commentary:

;; The engine of the mbork-tasks skill and CLI: tasks kept in three Org
;; files -- TODO.org (the work at hand), BACKLOG.org (everything else) and
;; CLOSED.org (done and canceled) -- in a task directory, changed only
;; through the commands here, so that neither an agent nor a script ever
;; writes the Org by hand.
;;
;; The CLI is the shell script `mbork-tasks' next to this file; it runs
;; `mbork-tasks-cli' in a batch Emacs.  `mbork-tasks-run' runs one command
;; from a list of arguments and returns the exit code, which is what the
;; tests call.
;;
;; The files are read into temporary buffers and written back with
;; `write-region', never visited: visiting would leave lock files, and a
;; buffer kept between two commands could go stale.  A file with unsaved
;; changes in some Emacs (a lock or autosave file next to it) is not
;; touched at all.

;;; Code:

(require 'org)
(require 'subr-x)
(require 'cl-lib)
(require 'seq)

;;;; Constants

(defconst mbork-tasks-file-names '("TODO.org" "BACKLOG.org" "CLOSED.org")
  "The task files, in the order commands list them.")

(defconst mbork-tasks-open-states '("TODO" "STARTED" "IN-REVIEW" "WAITING")
  "The states of a task not closed yet.")

(defconst mbork-tasks-closed-states '("DONE" "CANCELED")
  "The states of a closed task.")

(defconst mbork-tasks-file-states
  `(("TODO.org" . ,mbork-tasks-open-states)
    ("BACKLOG.org" . ("TODO"))
    ("CLOSED.org" . ,mbork-tasks-closed-states))
  "The states each task file may hold.")

(defconst mbork-tasks-file-roles
  '(("TODO.org" . "This file, =TODO.org=, holds the work at hand.")
    ("BACKLOG.org" . "This file, =BACKLOG.org=, holds the tasks not taken up yet.")
    ("CLOSED.org" . "This file, =CLOSED.org=, holds the closed tasks."))
  "What the legend of each task file says the file is for.")

(defconst mbork-tasks-file-titles
  '(("TODO.org" . "Tasks at hand")
    ("BACKLOG.org" . "Backlog")
    ("CLOSED.org" . "Closed tasks"))
  "The title of each task file, which goes on with \"for project NAME\".")

(defconst mbork-tasks-top-headlines '("How this file works" "Tasks" "Config")
  "The top-level headlines of every task file.")

(defconst mbork-tasks-format-version "1"
  "The value of the TASKS_FORMAT property this code writes and reads.")

(defconst mbork-tasks-default-wip-k 3
  "The WIP factor when Config has no WIP_K: TODO.org holds k(n+1) tasks.")

(defconst mbork-tasks-max-title-length 40
  "Titles longer than this get a lint warning.")

(defconst mbork-tasks-directory
  (file-name-directory (or load-file-name buffer-file-name))
  "The directory of this file, where the template lives.")

(defconst mbork-tasks-template
  (expand-file-name "task-file.template.org" mbork-tasks-directory)
  "The template of a task file, with {{ROLE}} and {{USER}} to fill.")

(defconst mbork-tasks-inactive-stamp-re
  "\\`\\[[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9] [A-Za-z]+\\( [0-9][0-9]:[0-9][0-9]\\)?\\]\\'"
  "A whole inactive Org timestamp, with or without a time.")

(defconst mbork-tasks-keyword-line-re "^[ \t]*#\\+\\([[:alnum:]_-]+\\):"
  "A #+KEYWORD: line, with the keyword as group 1.
Some keywords are in-buffer settings (#+TODO:, #+PROPERTY:,
#+SETUPFILE: ...), which Org reads anywhere in a file, so one inside
a task would change the whole file.  The lines of a block
(#+begin_src) have no colon.")

;;;; Errors and output

;; Commands report through these, never through `error': a failure carries
;; the exit code the CLI ends with -- 1 for a refused command or lint
;; errors, 2 for a file with unsaved changes.

(define-error 'mbork-tasks-error "mbork-tasks")

(defun mbork-tasks--fail (code format-string &rest args)
  "Stop the command with exit CODE and the message FORMAT-STRING with ARGS."
  (signal 'mbork-tasks-error (list code (apply #'format format-string args))))

;; Defined with the CLI, at the end.
(defvar mbork-tasks-commands)

(defun mbork-tasks--usage-error (name)
  "Stop the command NAME with exit 1 and its usage, from `mbork-tasks-commands'.
A NAME missing there is a mistake in the code, not the user's: an error."
  (let ((entry (or (assoc name mbork-tasks-commands)
                   (error "No command %s in mbork-tasks-commands" name))))
    (mbork-tasks--fail 1 "usage: mbork-tasks %s" (string-trim (concat name " " (nth 2 entry))))))

(defun mbork-tasks--out (format-string &rest args)
  "Print FORMAT-STRING with ARGS and a newline on stdout."
  (princ (apply #'format format-string args))
  (princ "\n"))

(defun mbork-tasks--err (format-string &rest args)
  "Print FORMAT-STRING with ARGS and a newline on stderr."
  (let ((text (apply #'format format-string args)))
    (if noninteractive
        (princ (concat text "\n") #'external-debugging-output)
      (message "%s" text))))

;;;; Time

(defun mbork-tasks--now ()
  "The current time; a function, so that tests can fix it."
  (current-time))

(defun mbork-tasks--stamp (&optional time)
  "An inactive Org timestamp of TIME, the current time by default."
  (let ((system-time-locale "C"))
    (format-time-string "[%Y-%m-%d %a %H:%M]" (or time (mbork-tasks--now)))))

;;;; Locating the task directory

(defun mbork-tasks--has-files-p (dir)
  "Non-nil when DIR holds all three task files."
  (seq-every-p (lambda (name) (file-exists-p (expand-file-name name dir)))
               mbork-tasks-file-names))

(defun mbork-tasks--repo-root (dir)
  "The root of the Git repository holding DIR, or nil."
  (locate-dominating-file dir ".git"))

(defun mbork-tasks--private-dir (dir)
  "The private directory of DIR's Git repository, or nil when it has none.
That is the single directory at the repository root whose name ends in
.local (.local itself included).  Several of them are an error."
  (let ((root (mbork-tasks--repo-root dir)))
    (when root
      (let ((found (seq-filter #'file-directory-p
                               (directory-files root t "\\.local\\'"))))
        (when (cdr found)
          (mbork-tasks--fail 1 "several private directories in %s: %s; keep one"
                             (abbreviate-file-name root)
                             (mapconcat #'file-name-nondirectory found ", ")))
        (car found)))))

(defun mbork-tasks--directory ()
  "The task directory for `default-directory'.
The current directory when it holds the task files; else the root of
its Git repository when that holds them (a team's task repository, run
from notes/, say); else tasks/ in the repository's private directory."
  (let ((root (mbork-tasks--repo-root default-directory)))
    (cond
     ((mbork-tasks--has-files-p default-directory)
      (file-name-as-directory (expand-file-name default-directory)))
     ((and root (mbork-tasks--has-files-p root))
      (file-name-as-directory (expand-file-name root)))
     (t (mbork-tasks--private-tasks-directory)))))

(defun mbork-tasks--private-tasks-directory ()
  "The task directory tasks/ in the private directory of the repository.
Stop when there is none, or it holds no task files."
  (let ((private (mbork-tasks--private-dir default-directory)))
    (unless private
      (mbork-tasks--fail 1 "%s; see `mbork-tasks init'"
                         "no task files here, and no *.local directory at the repository root"))
    (let ((tasks (file-name-as-directory (expand-file-name "tasks" private))))
      (unless (mbork-tasks--has-files-p tasks)
        (mbork-tasks--fail 1 "no task files in %s; see `mbork-tasks init'"
                           (abbreviate-file-name tasks)))
      tasks)))

;;;; Loading and saving the files

(defvar mbork-tasks--dir nil
  "The task directory of the running command.")

(defvar mbork-tasks--buffers nil
  "Alist of (FILE-NAME . BUFFER), the task files of the running command.")

(defvar mbork-tasks--written nil
  "The files the running command wrote, for the commit.")

(defvar-local mbork-tasks--path nil
  "The file a task buffer was read from, and is written back to.")
;; Re-running `org-mode' in a buffer must not lose it.
(put 'mbork-tasks--path 'permanent-local t)

(defun mbork-tasks--locked-p (file)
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

(defun mbork-tasks--check-unlocked (file)
  "Stop with exit code 2 when FILE has unsaved changes in some Emacs."
  (when (mbork-tasks--locked-p file)
    (mbork-tasks--fail 2 "%s: unsaved changes (an Emacs lock or autosave file exists); %s"
                       (file-relative-name file) "save it first")))

(defconst mbork-tasks-file-keywords '("TITLE" "STARTUP" "TODO" "PRIORITIES" "PROPERTY" "COLUMNS")
  "The #+KEYWORD: lines a task file may hold: the template's.
An allowlist, the simplest rule that is safe: Org follows a
#+SETUPFILE: when it sets up the buffer, reading another file or
fetching a URL, so every keyword the template lacks stops every
command, read-only ones too, before Org reads the file.  The check
covers the whole file, task bodies included, and harmless keywords
too, such as a block's #+NAME: or the #+RESULTS: that Babel writes.")

(defun mbork-tasks--check-keywords (path)
  "Stop unless the current buffer, PATH's text, holds only allowed keywords.
See `mbork-tasks-file-keywords'.  The text is not in Org mode yet.  All
the lines not allowed are reported at once, as lint errors are."
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search t)
          findings)
      (while (re-search-forward mbork-tasks-keyword-line-re nil t)
        (let ((keyword (upcase (match-string 1))))
          (unless (member keyword mbork-tasks-file-keywords)
            (push (mbork-tasks--finding path (line-number-at-pos) 'error
                                        "#+%s: is not one of a task file's keywords" keyword)
                  findings))))
      (when findings
        (mbork-tasks--fail-findings (nreverse findings)
                                    "%s holds keyword lines not allowed (above); remove them"
                                    (file-relative-name path))))))

(defun mbork-tasks--read-file (path)
  "A new Org buffer holding the contents of PATH.
Stop, leaving no buffer behind, when PATH holds a keyword not allowed;
see `mbork-tasks--check-keywords'."
  (mbork-tasks--check-unlocked path)
  (let ((buffer (generate-new-buffer
                 (format " *mbork-tasks %s*" (file-name-nondirectory path))))
        (done-flag nil))
    (unwind-protect
        (with-current-buffer buffer
          (when (file-exists-p path)
            (let ((coding-system-for-read 'utf-8))
              (insert-file-contents path)))
          (mbork-tasks--check-keywords path)
          (let ((org-inhibit-startup t))
            (delay-mode-hooks (org-mode)))
          (setq mbork-tasks--path path)
          (set-buffer-modified-p nil)
          (setq done-flag t))
      (unless done-flag
        (kill-buffer buffer)))
    buffer))

(defmacro mbork-tasks--with-file-buffer (path &rest body)
  "Run BODY in a buffer read from PATH, as `mbork-tasks--read-file' reads it.
The buffer is killed afterwards, whatever happens."
  (declare (indent 1) (debug t))
  (let ((buffer (make-symbol "buffer")))
    `(let ((,buffer (mbork-tasks--read-file ,path)))
       (unwind-protect
           (with-current-buffer ,buffer
             ,@body)
         (kill-buffer ,buffer)))))

(defun mbork-tasks--write-buffer (&optional path)
  "Write the current buffer to PATH, by default its task file."
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region nil nil (or path mbork-tasks--path) nil 'silent))
  (set-buffer-modified-p nil))

(defun mbork-tasks--file-string (file)
  "The contents of FILE, read as UTF-8."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8))
      (insert-file-contents file))
    (buffer-string)))

(defun mbork-tasks--property-drawer (properties)
  "A property drawer holding PROPERTIES, an alist of names and values."
  (concat ":PROPERTIES:\n"
          (mapconcat (lambda (pair)
                       (concat (format org-property-format (concat ":" (car pair) ":") (cdr pair))
                               "\n"))
                     properties "")
          ":END:\n"))

;; Two commands at once -- two agents, say -- would each read the files,
;; change them and write them back, and the second write would lose the
;; first's change.  So a command holds a lock on the task directory from
;; before it reads until after it writes: a symbolic link, made
;; atomically, pointing to USER@HOST.PID, as Emacs's own lock files do.

(defconst mbork-tasks-lock-name ".mbork-tasks.lock"
  "The lock file in the task directory.")

(defvar mbork-tasks-lock-tries 20
  "How many times a command tries to take a held lock before it gives up.
The tries are a quarter of a second apart.")

(defun mbork-tasks--lock-owner ()
  "What the lock of this process points to: USER@HOST.PID."
  (format "%s@%s.%d" (user-login-name) (system-name) (emacs-pid)))

(defun mbork-tasks--stale-lock-p (owner)
  "Non-nil when the lock OWNER is a process of this host that is gone."
  (and (string-match "@\\(.*\\)\\.\\([0-9]+\\)\\'" owner)
       (equal (match-string 1 owner) (system-name))
       (not (process-attributes (string-to-number (match-string 2 owner))))))

(defun mbork-tasks--break-stale-lock (lock owner)
  "Remove LOCK, left by OWNER, a process that is gone.
Two commands can find the same stale lock, and the slower one would
delete the lock the faster one has just taken.  So the lock is first
renamed to a fresh, random name, which is atomic: only one of them
gets the stale lock.  The other gets the new one, and puts it back.
Should a third command take the lock in that moment, a write can still
be lost; that needs three commands at once and a stale lock.  Should
the new lock's owner finish in that moment, its lock comes back after
it has gone: stale, so the next command breaks it.

Anything at LOCK but a symlink is no lock but someone's file or
directory: it goes back untouched, and the lock stays taken, so the
command stops with exit code 2.  Should a lock have been taken at
LOCK meanwhile, that file or directory stays at the fresh name.

The rename never overwrites anything already at the fresh name: it
fails, and LOCK stays as it is."
  (let ((mine (make-temp-name (concat lock "."))))
    (condition-case nil
        (progn
          (rename-file lock mine)
          (let ((target (file-symlink-p mine)))
            (if (null target)
                (condition-case nil
                    (rename-file mine lock)
                  (file-already-exists nil))
              (unless (equal target owner)
                (condition-case nil
                    (make-symbolic-link target lock)
                  (file-already-exists nil)))
              (delete-file mine))))
      ;; Another command has renamed it first.
      (file-missing nil)
      ;; The fresh name taken after all: leave the lock alone.
      (file-already-exists nil))))

(defun mbork-tasks--lock (dir)
  "Take the lock of the task directory DIR; return its file name.
Wait while another command holds it, and stop with exit code 2 when it
does not let go."
  (let ((lock (expand-file-name mbork-tasks-lock-name dir))
        (tries mbork-tasks-lock-tries)
        taken-flag)
    (while (not taken-flag)
      (condition-case nil
          (progn
            (make-symbolic-link (mbork-tasks--lock-owner) lock)
            (setq taken-flag t))
        (file-already-exists
         (let ((owner (file-symlink-p lock)))
           (cond ((and owner (mbork-tasks--stale-lock-p owner))
                  (mbork-tasks--break-stale-lock lock owner))
                 ((<= (setq tries (1- tries)) 0)
                  (mbork-tasks--fail 2 "%s is locked by %s; %s"
                                     (abbreviate-file-name dir) (or owner "?")
                                     "if no command is running, delete the lock"))
                 (t (sleep-for 0.25)))))))
    lock))

(defmacro mbork-tasks--with-files (&rest body)
  "Run BODY with the task files of `default-directory' read into buffers.
The task directory is locked meanwhile; see `mbork-tasks--lock'."
  (declare (indent 0) (debug t))
  (let ((lock (make-symbol "lock")))
    `(let* ((mbork-tasks--dir (mbork-tasks--directory))
            (mbork-tasks--buffers nil)
            (mbork-tasks--written nil)
            (,lock (mbork-tasks--lock mbork-tasks--dir)))
       (unwind-protect
           (progn
             (dolist (name mbork-tasks-file-names)
               (push (cons name (mbork-tasks--read-file
                                 (expand-file-name name mbork-tasks--dir)))
                     mbork-tasks--buffers))
             (setq mbork-tasks--buffers (nreverse mbork-tasks--buffers))
             ,@body)
         (dolist (entry mbork-tasks--buffers)
           (kill-buffer (cdr entry)))
         (delete-file ,lock)))))

(defun mbork-tasks--buffer (name)
  "The buffer of the task file NAME."
  (cdr (assoc name mbork-tasks--buffers)))

(defun mbork-tasks--save ()
  "Write back every modified task buffer, adding them to `mbork-tasks--written'."
  (dolist (entry mbork-tasks--buffers)
    (with-current-buffer (cdr entry)
      (when (buffer-modified-p)
        (mbork-tasks--write-buffer)
        (push mbork-tasks--path mbork-tasks--written)))))

;;;; Parsing tasks

;; A task is a plist: :file (its file name), :buffer, :pos (a marker at
;; the headline), :line, :state, :priority (a character or nil), :id,
;; :title and :tags (the tag string or nil).

(defconst mbork-tasks-id-re "T[0-9]+"
  "A task ID, as a regexp valid in Emacs and in POSIX ERE.
The completion scripts give it to sed -E.")

(defconst mbork-tasks-heading-re
  (concat "\\`\\(" mbork-tasks-id-re "\\)\\(?:[ \t]+\\(.*\\)\\)?\\'")
  "A task's headline text: the ID, then the title.")

(defun mbork-tasks--subtree-end ()
  "The end of the subtree at point.
That is where the next headline of its level, or a higher one, starts."
  (save-excursion (org-end-of-subtree t t) (point)))

(defun mbork-tasks--top-headlines ()
  "The top-level headlines of the current buffer, in order, as Org parses them.
Each is a plist of :title (without the tags), :pos, :line, :keyword and
:priority."
  (org-with-wide-buffer
   (goto-char (point-min))
   (let (headlines)
     (while (re-search-forward org-outline-regexp-bol nil t)
       (when (= (org-current-level) 1)
         (let ((components (org-heading-components)))
           (push (list :title (or (nth 4 components) "")
                       :pos (line-beginning-position)
                       :line (line-number-at-pos)
                       :keyword (nth 2 components)
                       :priority (nth 3 components))
                 headlines))))
     (nreverse headlines))))

(defun mbork-tasks--section-bounds (title)
  "The bounds (BEG . END) of the top-level section TITLE, or nil.
BEG is the start of its headline, END the start of the next top-level
one.  A headline with a TODO keyword or a priority is no section."
  (let ((headline (seq-find (lambda (headline)
                              (and (equal (plist-get headline :title) title)
                                   (null (plist-get headline :keyword))
                                   (null (plist-get headline :priority))))
                            (mbork-tasks--top-headlines))))
    (when headline
      (org-with-wide-buffer
       (goto-char (plist-get headline :pos))
       (cons (point) (mbork-tasks--subtree-end))))))

(defun mbork-tasks--task-at-point (file)
  "The task whose headline is at point, in the buffer of FILE."
  (let* ((components (org-heading-components))
         (heading (or (nth 4 components) ""))
         (matched (string-match mbork-tasks-heading-re heading)))
    (list :file file
          :buffer (current-buffer)
          ;; A marker, so that an edit elsewhere in the buffer does not
          ;; leave it pointing into another task.
          :pos (copy-marker (line-beginning-position))
          :line (line-number-at-pos)
          :state (nth 2 components)
          :priority (nth 3 components)
          :id (and matched (match-string 1 heading))
          :title (if matched (or (match-string 2 heading) "") heading)
          :tags (nth 5 components))))

(defun mbork-tasks--file-tasks (file)
  "The tasks of the task file FILE: the level-2 headlines under * Tasks."
  (with-current-buffer (mbork-tasks--buffer file)
    (let ((bounds (mbork-tasks--section-bounds "Tasks"))
          tasks)
      (when bounds
        (org-with-wide-buffer
         (goto-char (car bounds))
         (forward-line 1)
         (while (re-search-forward "^\\*\\* " (cdr bounds) t)
           (save-excursion
             (beginning-of-line)
             (push (mbork-tasks--task-at-point file) tasks)))))
      (nreverse tasks))))

(defun mbork-tasks--all-tasks ()
  "The tasks of all three files, in file order."
  (seq-mapcat #'mbork-tasks--file-tasks mbork-tasks-file-names))

(defun mbork-tasks--normalize-id (id)
  "ID as written in a headline: T42 from t42, T42 or 42."
  (let ((id (upcase id)))
    (cond ((string-match-p (concat "\\`" mbork-tasks-id-re "\\'") id) id)
          ((string-match-p "\\`[0-9]+\\'" id) (concat "T" id))
          (t (mbork-tasks--fail 1 "not a task ID: %s" id)))))

(defun mbork-tasks--tasks-with-id (id tasks)
  "The tasks among TASKS whose ID is ID."
  (seq-filter (lambda (task) (equal (plist-get task :id) id)) tasks))

(defun mbork-tasks--find (id)
  "The task with ID; stop when there is none, or several."
  (let* ((id (mbork-tasks--normalize-id id))
         (found (mbork-tasks--tasks-with-id id (mbork-tasks--all-tasks))))
    (cond ((null found) (mbork-tasks--fail 1 "no task %s" id))
          ((cdr found)
           (mbork-tasks--fail 1 "%s is duplicated (%s); see `mbork-tasks renumber'" id
                              (mapconcat #'mbork-tasks--where found ", ")))
          (t (car found)))))

(defun mbork-tasks--where (task)
  "FILE:LINE of TASK."
  (format "%s:%d" (plist-get task :file) (plist-get task :line)))

(defmacro mbork-tasks--at (task &rest body)
  "Run BODY with point at TASK's headline, in its buffer."
  (declare (indent 1) (debug t))
  `(with-current-buffer (plist-get ,task :buffer)
     (org-with-wide-buffer
      (goto-char (plist-get ,task :pos))
      ,@body)))

(defun mbork-tasks--prop (task property)
  "The value of TASK's PROPERTY, or nil (an empty value counts as none)."
  (let ((value (mbork-tasks--at task (org-entry-get nil property))))
    (and value (not (string-empty-p (string-trim value))) (string-trim value))))

(defun mbork-tasks--blockers (task)
  "The IDs in TASK's BLOCKED_BY."
  (split-string (or (mbork-tasks--prop task "BLOCKED_BY") "")))

(defun mbork-tasks--body-bounds ()
  "The bounds (BEG . END) of the description of the task at point.
It starts after the planning line and the drawers, and ends where the
task's subtree does."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (mbork-tasks--subtree-end)))
      (org-end-of-meta-data t)
      (cons (min (point) end) end))))

(defun mbork-tasks--body (task)
  "The description of TASK."
  (mbork-tasks--at task
    (let ((bounds (mbork-tasks--body-bounds)))
      (buffer-substring-no-properties (car bounds) (cdr bounds)))))

;;;; Config

(defun mbork-tasks--keyword-property (name &optional file)
  "The value of the #+PROPERTY NAME in the task file FILE, or nil.
FILE is TODO.org by default: the lint makes every file's Config the same."
  (with-current-buffer (mbork-tasks--buffer (or file "TODO.org"))
    (cdr (assoc name org-keyword-properties))))

(defun mbork-tasks--assignees ()
  "The team: the handles in ASSIGNEE_ALL."
  (split-string (or (mbork-tasks--keyword-property "ASSIGNEE_ALL") "")))

(defun mbork-tasks--wip-k ()
  "The WIP factor k: TODO.org may hold k(n+1) tasks for n people."
  (let ((value (mbork-tasks--keyword-property "WIP_K")))
    (if (and value (string-match-p "\\`[0-9]+\\'" (string-trim value)))
        (string-to-number value)
      mbork-tasks-default-wip-k)))

(defun mbork-tasks--wip-limit ()
  "How many tasks TODO.org may hold."
  (* (mbork-tasks--wip-k) (1+ (length (mbork-tasks--assignees)))))

(defun mbork-tasks--identity ()
  "The handle of whoever runs the command.
MBORK_TASKS_USER, which must be in ASSIGNEE_ALL; when it is unset, the
only handle there, if there is only one."
  (let ((env (getenv "MBORK_TASKS_USER"))
        (team (mbork-tasks--assignees)))
    (cond ((and env (not (string-empty-p env)))
           (unless (member env team)
             (mbork-tasks--fail 1 "MBORK_TASKS_USER is %s, which is not in ASSIGNEE_ALL (%s)"
                                env (string-join team " ")))
           env)
          ((= (length team) 1) (car team))
          (t (mbork-tasks--fail 1 "set MBORK_TASKS_USER to one of: %s"
                                (string-join team " "))))))

;;;; Lint

;; A finding is (FILE LINE SEVERITY MESSAGE), SEVERITY being `error' or
;; `warning'.  Errors break an invariant the commands rely on; warnings are
;; advice.  No check ever changes a file.

(defun mbork-tasks--finding (file line severity format-string &rest args)
  "A finding in FILE at LINE."
  (list file line severity (apply #'format format-string args)))

(defun mbork-tasks--section-text (title)
  "The text of the top-level section TITLE in the current buffer, or nil."
  (let ((bounds (mbork-tasks--section-bounds title)))
    (and bounds
         (string-trim-right
          (buffer-substring-no-properties (car bounds) (cdr bounds))))))

(defun mbork-tasks--lint-structure (file)
  "Findings about the top-level headlines and the Config of FILE."
  (with-current-buffer (mbork-tasks--buffer file)
    (let ((headlines (mbork-tasks--top-headlines))
          findings titles)
      (dolist (headline headlines)
        (if (or (plist-get headline :keyword) (plist-get headline :priority))
            (push (mbork-tasks--finding file (plist-get headline :line) 'error
                                        "a TODO keyword or priority on top-level headline \"%s\""
                                        (plist-get headline :title))
                  findings)
          (push (cons (plist-get headline :title) (plist-get headline :line)) titles)))
      (setq titles (nreverse titles))
      (dolist (title mbork-tasks-top-headlines)
        (unless (assoc title titles)
          (push (mbork-tasks--finding file 1 'error "no top-level headline \"%s\"" title)
                findings)))
      (dolist (title titles)
        (unless (member (car title) mbork-tasks-top-headlines)
          (push (mbork-tasks--finding file (cdr title) 'warning
                                      "unexpected top-level headline \"%s\"" (car title))
                findings)))
      (let ((version (mbork-tasks--keyword-property "TASKS_FORMAT" file)))
        (unless (equal version mbork-tasks-format-version)
          (push (mbork-tasks--finding file 1 'error "TASKS_FORMAT is %s, not %s"
                                      (or version "missing") mbork-tasks-format-version)
                findings)))
      (unless (equal file "TODO.org")
        (let ((mine (mbork-tasks--section-text "Config"))
              (reference (with-current-buffer (mbork-tasks--buffer "TODO.org")
                           (mbork-tasks--section-text "Config"))))
          (unless (equal mine reference)
            (push (mbork-tasks--finding file (or (cdr (assoc "Config" titles)) 1) 'error
                                        "Config differs from the one in TODO.org")
                  findings))))
      (nreverse findings))))

(defun mbork-tasks--lint-tasks-section (file)
  "Findings about lines of FILE's * Tasks that no task may hold.
Those are nested headlines (tasks are flat) and #+KEYWORD: lines,
which belong in * Config; see `mbork-tasks-keyword-line-re'.  Only
the template's keywords get this far, since the others stop the
command before the lint runs."
  (with-current-buffer (mbork-tasks--buffer file)
    (let ((bounds (mbork-tasks--section-bounds "Tasks"))
          (case-fold-search t)
          findings)
      (when bounds
        (org-with-wide-buffer
         (goto-char (car bounds))
         (while (re-search-forward "^\\*\\*\\*+ " (cdr bounds) t)
           (push (mbork-tasks--finding file (line-number-at-pos) 'error
                                       "a headline inside a task; tasks are flat")
                 findings))
         (goto-char (car bounds))
         (while (re-search-forward mbork-tasks-keyword-line-re (cdr bounds) t)
           (push (mbork-tasks--finding file (line-number-at-pos) 'error
                                       "%s inside * Tasks; keyword lines belong in * Config"
                                       (string-trim (match-string 0)))
                 findings))))
      (seq-sort-by #'cadr #'< findings))))

(defun mbork-tasks--lint-task (task team ids)
  "Findings about TASK, given the TEAM's handles and all task IDS."
  (let* ((file (plist-get task :file))
         (line (plist-get task :line))
         (state (plist-get task :state))
         (title (plist-get task :title))
         (findings nil))
    (cl-flet ((add (severity format-string &rest args)
                (push (apply #'mbork-tasks--finding file line severity format-string args)
                      findings)))
      (cond ((null state)
             (add 'error "no state keyword"))
            ((not (member state (cdr (assoc file mbork-tasks-file-states))))
             (add 'error "%s in %s, which holds only %s" state file
                  (string-join (cdr (assoc file mbork-tasks-file-states)) ", "))))
      (if (null (plist-get task :id))
          (add 'error "no task ID (T<n>) as the first word of the headline")
        (when (string-empty-p title)
          (add 'error "no title")))
      (when (> (length title) mbork-tasks-max-title-length)
        (add 'warning "title longer than %d characters" mbork-tasks-max-title-length))
      (let ((created (mbork-tasks--prop task "CREATED")))
        (cond ((null created) (add 'error "no CREATED property"))
              ((not (string-match-p mbork-tasks-inactive-stamp-re created))
               (add 'error "CREATED is not an inactive timestamp: %s" created))))
      (let ((creator (mbork-tasks--prop task "CREATED_BY")))
        (cond ((null creator) (add 'error "no CREATED_BY property"))
              ((not (member creator team))
               (add 'error "CREATED_BY %s is not in ASSIGNEE_ALL" creator))))
      (let ((assignee (mbork-tasks--prop task "ASSIGNEE")))
        (when (and assignee (not (member assignee team)))
          (add 'error "ASSIGNEE %s is not in ASSIGNEE_ALL" assignee)))
      (dolist (blocker (mbork-tasks--blockers task))
        (unless (member blocker ids)
          (add 'error "BLOCKED_BY names %s, which is no task" blocker)))
      (when (and (member state mbork-tasks-open-states)
                 (not (string-match-p "Done when:" (mbork-tasks--body task))))
        (add 'warning "the description has no \"Done when:\"")))
    (nreverse findings)))

(defun mbork-tasks--lint-ids (tasks)
  "Findings about IDs that more than one of TASKS has."
  (let ((by-id (make-hash-table :test #'equal))
        findings)
    (dolist (task tasks)
      (when (plist-get task :id)
        (push task (gethash (plist-get task :id) by-id))))
    (dolist (task tasks)
      (let ((others (remq task (gethash (plist-get task :id) by-id))))
        (when (and (plist-get task :id) others)
          (push (mbork-tasks--finding (plist-get task :file) (plist-get task :line) 'error
                                      "%s is also at %s" (plist-get task :id)
                                      (mapconcat #'mbork-tasks--where (reverse others) ", "))
                findings))))
    (nreverse findings)))

(defun mbork-tasks--lint-wip ()
  "A finding when TODO.org holds more tasks than the WIP limit."
  (let ((count (length (mbork-tasks--file-tasks "TODO.org")))
        (limit (mbork-tasks--wip-limit)))
    (when (> count limit)
      (list (mbork-tasks--finding
             "TODO.org"
             (with-current-buffer (mbork-tasks--buffer "TODO.org")
               (let ((bounds (mbork-tasks--section-bounds "Tasks")))
                 (if bounds (line-number-at-pos (car bounds)) 1)))
             'warning "%d tasks, over the limit of %d (WIP_K %d, %d people); %s"
             count limit (mbork-tasks--wip-k) (length (mbork-tasks--assignees))
             "demote some")))))

(defun mbork-tasks--lint ()
  "All findings about the loaded task files."
  (let* ((tasks (mbork-tasks--all-tasks))
         (team (mbork-tasks--assignees))
         (ids (delq nil (mapcar (lambda (task) (plist-get task :id)) tasks)))
         (findings nil))
    (dolist (file mbork-tasks-file-names)
      (setq findings (append findings
                             (mbork-tasks--lint-structure file)
                             (mbork-tasks--lint-tasks-section file))))
    (unless team
      (push (mbork-tasks--finding "TODO.org" 1 'error "ASSIGNEE_ALL lists nobody") findings))
    (dolist (task tasks)
      (setq findings (append findings (mbork-tasks--lint-task task team ids))))
    (setq findings (append findings (mbork-tasks--lint-ids tasks) (mbork-tasks--lint-wip)
                           (mbork-tasks--lint-notes ids)))
    (seq-sort-by (lambda (finding)
                   (+ (* 1000000 (or (seq-position mbork-tasks-file-names (nth 0 finding))
                                     (length mbork-tasks-file-names)))
                      (nth 1 finding)))
                 #'< findings)))

(defun mbork-tasks--lint-notes (ids)
  "Findings about notes files of no task among IDS."
  (delq nil (mapcar (lambda (path)
                      (unless (member (file-name-base path) ids)
                        (mbork-tasks--finding (file-relative-name path mbork-tasks--dir) 1
                                              'warning "notes of no task")))
                    (mbork-tasks--notes-files))))

(defun mbork-tasks--format-finding (finding)
  "FINDING as FILE:LINE: SEVERITY: MESSAGE, FILE relative to the current directory."
  (pcase-let ((`(,file ,line ,severity ,message) finding))
    (format "%s:%d: %s: %s"
            (file-relative-name (expand-file-name file mbork-tasks--dir))
            line severity message)))

(defun mbork-tasks--fail-findings (findings format-string &rest args)
  "Print FINDINGS on stderr, one per line, then fail with exit code 1.
The failure message is FORMAT-STRING formatted with ARGS; it points
to the findings above."
  (dolist (finding findings)
    (mbork-tasks--err "%s" (mbork-tasks--format-finding finding)))
  (apply #'mbork-tasks--fail 1 format-string args))

(defun mbork-tasks--errors (findings)
  "The errors among FINDINGS."
  (seq-filter (lambda (finding) (eq (nth 2 finding) 'error)) findings))

(defun mbork-tasks--require-clean (&optional ignored)
  "Stop when the task files have lint errors; every writing command calls it.
So whatever a merge or a hand edit broke is caught before anything is
written on top of it.  Errors whose message matches the regexp IGNORED
do not count."
  (let ((errors (seq-remove (lambda (finding)
                              (and ignored (string-match-p ignored (nth 3 finding))))
                            (mbork-tasks--errors (mbork-tasks--lint)))))
    (when errors
      (mbork-tasks--fail-findings errors
                                  "the task files have lint errors (above); fix them first"))))

;;;; Arguments

(defun mbork-tasks--parse-options (args valued &optional flags)
  "Split ARGS into (OPTIONS . POSITIONAL).
VALUED lists the options taking a value (\"--priority\"), FLAGS those
taking none.  OPTIONS is an alist from option to value (t for a flag)."
  (let (options positional)
    (while args
      (let ((arg (pop args)))
        (cond ((member arg valued)
               (unless args
                 (mbork-tasks--fail 1 "%s needs a value" arg))
               (push (cons arg (pop args)) options))
              ((member arg flags)
               (push (cons arg t) options))
              ((and (string-prefix-p "-" arg) (> (length arg) 1)
                    (not (string-match-p "\\`-[0-9]" arg)))
               (mbork-tasks--fail 1 "unknown option %s" arg))
              (t (push arg positional)))))
    (cons (nreverse options) (nreverse positional))))

(defun mbork-tasks--check-text (text source what)
  "Stop unless TEXT, from SOURCE, is fit for WHAT in a task file.
The text must not hold a headline, a line that opens or closes a drawer
of Org's own, which would break the task's structure, or a #+KEYWORD:
line: some keywords are settings of the whole file, and the template
allows none in a task (see `mbork-tasks-file-keywords')."
  (let ((case-fold-search t))
    (when (string-match "^\\*+[ \t]" text)
      (mbork-tasks--fail 1 "%s holds a headline (a line starting with *), not allowed in %s"
                         source what))
    (when (string-match "^[ \t]*:\\(PROPERTIES\\|LOGBOOK\\|END\\):[ \t]*$" text)
      (mbork-tasks--fail 1 "%s holds a :%s: line, not allowed in %s"
                         source (upcase (match-string 1 text)) what))
    (when (string-match mbork-tasks-keyword-line-re text)
      (mbork-tasks--fail 1 "%s holds a %s line, not allowed in %s (no keyword lines in a task)"
                         source (string-trim (match-string 0 text)) what))))

(defun mbork-tasks--read-text-file (file what)
  "The contents of FILE, checked to be fit for WHAT in a task file.
See `mbork-tasks--check-text' for what it must not hold."
  (unless (file-readable-p file)
    (mbork-tasks--fail 1 "cannot read %s" file))
  (let ((text (mbork-tasks--file-string file)))
    (mbork-tasks--check-text text file what)
    (setq text (string-trim-right text))
    (if (string-empty-p text) "" (concat text "\n"))))

(defun mbork-tasks--check-one-line (value what)
  "Stop when VALUE, for WHAT, spans more than one line."
  (when (string-match-p "\n" value)
    (mbork-tasks--fail 1 "%s must be one line" what)))

(defconst mbork-tasks-trailing-tags-re
  "\\(?:\\`\\|[ \t]\\):[[:alnum:]_@#%:]+:[ \t]*\\'"
  "The end of a headline that Org reads as its tags.
As Org's headline regexp has it, empty tags (:a::b:) included.")

(defun mbork-tasks--check-title (title)
  "Stop unless TITLE is one line and ends in nothing Org reads as tags."
  (mbork-tasks--check-one-line title "the title")
  (when (string-match-p mbork-tasks-trailing-tags-re title)
    (mbork-tasks--fail 1 "the title ends in what Org reads as tags; use --tags or set ID tags")))

(defun mbork-tasks--check-date (value what)
  "VALUE, a date YYYY-MM-DD for WHAT, as a time; stop unless it is one.
Org's parser guesses at anything else, and rolls an impossible date
like 2026-02-30 over into the next month: the date must format back to
VALUE."
  (unless (string-match-p "\\`[0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9]\\'" value)
    (mbork-tasks--fail 1 "%s needs a date, YYYY-MM-DD, not %s" what value))
  (let ((time (org-read-date nil t value)))
    (unless (equal (format-time-string "%Y-%m-%d" time) value)
      (mbork-tasks--fail 1 "%s: no such date" value))
    time))

(defconst mbork-tasks-priorities '("A" "B" "C")
  "The priorities, highest first.
The template's #+PRIORITIES: gives the highest, the lowest and the
default, A C B; a test keeps the two in step.")

(defun mbork-tasks--check-priority (value)
  "VALUE as a priority character; stop unless it is one of the priorities.
See `mbork-tasks-priorities'."
  (let ((value (upcase value)))
    (unless (member value mbork-tasks-priorities)
      (mbork-tasks--fail 1 "priority %s is not one of %s" value
                         (string-join mbork-tasks-priorities ", ")))
    (string-to-char value)))

(defun mbork-tasks--check-settable (property)
  "Stop when PROPERTY is not for `mbork-tasks set' to change."
  (cond ((member property '("CREATED" "CREATED_BY"))
         (mbork-tasks--fail 1 "%s is set when a task is added, and never changed" property))
        ((member property org-special-properties)
         (mbork-tasks--fail 1 "%s is one of Org's special properties" property))))

(defun mbork-tasks--check-property (property value)
  "Stop unless VALUE is fit for PROPERTY; return VALUE, normalized."
  (mbork-tasks--check-settable property)
  (pcase property
    ("ASSIGNEE"
     (unless (member value (mbork-tasks--assignees))
       (mbork-tasks--fail 1 "%s is not in ASSIGNEE_ALL (%s)" value
                          (string-join (mbork-tasks--assignees) " ")))
     value)
    ("Effort"
     (unless (string-match-p "\\`[0-9]+:[0-5][0-9]\\'" value)
       (mbork-tasks--fail 1 "Effort %s is not H:MM" value))
     value)
    ((or "SLOC" "SLOC_ACTUAL")
     (unless (string-match-p "\\`[0-9]+\\'" value)
       (mbork-tasks--fail 1 "%s %s is not a number" property value))
     value)
    ("BLOCKED_BY"
     (let ((ids (mapcar #'mbork-tasks--normalize-id (split-string value "[ ,]+" t))))
       (dolist (id ids)
         (mbork-tasks--find id))
       (string-join ids " ")))
    (_ value)))

(defconst mbork-tasks-add-property-options
  '(("--assignee" . "ASSIGNEE") ("--effort" . "Effort")
    ("--sloc" . "SLOC") ("--blocked-by" . "BLOCKED_BY"))
  "The options of `mbork-tasks add' that set a property, and the property.")

(defconst mbork-tasks-known-properties
  (append (mapcar #'cdr mbork-tasks-add-property-options) '("SLOC_ACTUAL"))
  "Properties written with the case given here, whatever case the user types.")

(defun mbork-tasks--property-name (name)
  "NAME as a property: a known one in its own case, any other upcased.
Stop unless NAME is letters, digits, _ and -."
  (unless (string-match-p "\\`[[:alnum:]_-]+\\'" name)
    (mbork-tasks--fail 1 "not a property name: %s" name))
  (or (seq-find (lambda (known) (string-equal-ignore-case known name))
                mbork-tasks-known-properties)
      (upcase name)))

;;;; Writing tasks

(defun mbork-tasks--headline-text (state priority id title tags)
  "A task headline, without the tag alignment."
  (concat "** " state
          (if priority (format " [#%c]" priority) "")
          " " id
          (if (string-empty-p title) "" (concat " " title))
          (if tags (concat " " tags) "")))

(defun mbork-tasks--rewrite-headline (task &rest changes)
  "Rewrite TASK's headline with CHANGES.
CHANGES is a plist of :state, :priority, :id, :title and :tags; a nil
:priority or :tags in it removes that."
  (cl-flet ((value (key) (if (plist-member changes key)
                             (plist-get changes key)
                           (plist-get task key))))
    (mbork-tasks--at task
      (delete-region (line-beginning-position) (line-end-position))
      (insert (mbork-tasks--headline-text (value :state) (value :priority)
                                          (value :id) (value :title) (value :tags)))
      (when (value :tags)
        (org-align-tags)))))

(defun mbork-tasks--normalize-tags (value)
  "VALUE (\"ui:db\", \":ui:db:\" or \"ui db\") as an Org tag string, or nil."
  (let ((tags (split-string value "[: \t]+" t)))
    (dolist (tag tags)
      (unless (string-match-p "\\`[[:alnum:]_@#%]+\\'" tag)
        (mbork-tasks--fail 1 "not a valid tag: %s" tag)))
    (and tags (concat ":" (string-join tags ":") ":"))))

(defun mbork-tasks--set-body (task text)
  "Replace TASK's description with TEXT."
  (mbork-tasks--at task
    (let ((bounds (mbork-tasks--body-bounds)))
      (goto-char (car bounds))
      ;; At the end of a buffer without a final newline, the body starts
      ;; on the meta-data's last line.
      (unless (bolp)
        (insert "\n")
        (setq bounds (cons (point) (1+ (cdr bounds)))))
      (delete-region (car bounds) (cdr bounds))
      (insert text))))

(defun mbork-tasks--next-id ()
  "The ID for a new task: one more than the largest in the three files."
  (format "T%d" (1+ (apply #'max 0 (mapcar (lambda (task)
                                             (let ((id (plist-get task :id)))
                                               (if id (string-to-number (substring id 1)) 0)))
                                           (mbork-tasks--all-tasks))))))

(defun mbork-tasks--append-task (file text)
  "Append TEXT, a whole task, at the end of the * Tasks section of FILE.
Return the position of its headline."
  (with-current-buffer (mbork-tasks--buffer file)
    (org-with-wide-buffer
     (let ((bounds (or (mbork-tasks--section-bounds "Tasks")
                       (mbork-tasks--fail 1 "%s has no * Tasks headline" file))))
       (goto-char (cdr bounds))
       (unless (bolp)
         (insert "\n"))
       (let ((start (point)))
         (insert text)
         (unless (bolp)
           (insert "\n"))
         start)))))

(defun mbork-tasks--write (format-string &rest args)
  "Write back what the command changed, report FORMAT-STRING with ARGS, commit.
The report is the commit message.  Warn on stderr when TODO.org is now
over the WIP limit."
  (let ((report (apply #'format format-string args)))
    (mbork-tasks--save)
    (mbork-tasks--out "%s" report)
    (mbork-tasks--commit (reverse mbork-tasks--written) report)
    (dolist (finding (mbork-tasks--lint-wip))
      (mbork-tasks--err "warning: TODO.org: %s" (nth 3 finding)))))

;;;; Committing

;; Every write is committed at once, to the version control the task
;; directory's layout implies: RCS when it has an RCS/ subdirectory (a
;; personal task directory, inside a git-ignored *.local), Git when it is
;; the top of a Git work tree (a team's task repository).  Anything else,
;; task files inside a project's own work tree in particular, is not
;; committed: a commit there would land in the middle of someone's work.
;; Nothing is ever pulled or pushed.

(defun mbork-tasks--call (program &rest args)
  "Run PROGRAM with ARGS; return nil on success.
On failure, return its output, or why it could not run."
  (with-temp-buffer
    (condition-case err
        (unless (eq 0 (apply #'call-process program nil t nil args))
          (string-trim (buffer-string)))
      (file-missing (error-message-string err)))))

(defun mbork-tasks--git (&rest args)
  "Run git with ARGS in `default-directory'; return its output.
Return nil when it fails, or when there is no git to run."
  (with-temp-buffer
    (condition-case nil
        (when (eq 0 (apply #'call-process "git" nil '(t nil) nil args))
          (string-trim (buffer-string)))
      (file-missing nil))))

(defun mbork-tasks--git-top-p (dir)
  "Non-nil when DIR is the top of a Git work tree."
  (let* ((default-directory dir)
         (top (mbork-tasks--git "rev-parse" "--show-toplevel")))
    (and top (file-equal-p top dir))))

(defun mbork-tasks--vcs (dir)
  "The version control of the task directory DIR: `rcs', `git' or nil."
  (cond ((file-directory-p (expand-file-name "RCS" dir)) 'rcs)
        ((mbork-tasks--git-top-p dir) 'git)))

(defun mbork-tasks--rcs-ci (path message)
  "Check PATH in to RCS with MESSAGE, keeping it locked and editable.
Return non-nil when a revision was checked in: not when PATH is
unchanged since the last one, nor when the check-in failed."
  (make-directory (expand-file-name "RCS" (file-name-directory path)) t)
  ;; rcsdiff succeeds when PATH has no changes, and fails when it has
  ;; some, or no revision yet.
  (when (mbork-tasks--call "rcsdiff" "-q" path)
    (let ((failure (mbork-tasks--call "ci" "-l" "-q" (concat "-m" message)
                                      (concat "-t-" message) path)))
      (if failure
          (progn
            (mbork-tasks--err "warning: RCS check-in of %s failed: %s"
                              (file-relative-name path) failure)
            nil)
        t))))

(defun mbork-tasks--git-commit (dir paths message)
  "Commit PATHS, and nothing else, in the Git repository DIR with MESSAGE.
Return non-nil when a commit was made: not when PATHS are unchanged, nor
when Git failed."
  (let* ((default-directory dir)
         (relative (mapcar (lambda (path) (file-relative-name path dir)) paths))
         (failure (apply #'mbork-tasks--call "git" "add" "--all" "--" relative))
         ;; git diff --quiet fails when there is something to commit.
         (changed-flag (and (not failure)
                            (apply #'mbork-tasks--call "git" "diff" "--cached" "--quiet"
                                   "--" relative)
                            t)))
    (when changed-flag
      (setq failure (apply #'mbork-tasks--call "git" "commit" "--quiet" "--only"
                           "-m" message "--" relative)))
    (when failure
      (mbork-tasks--err "warning: Git commit failed: %s" failure))
    (and changed-flag (not failure))))

(defun mbork-tasks--commit (paths message &optional dir)
  "Commit PATHS of the task directory DIR (the current one) with MESSAGE.
Return non-nil when something was committed."
  (let ((dir (or dir mbork-tasks--dir)))
    (when paths
      (pcase (mbork-tasks--vcs dir)
        ('rcs
         ;; A file renamed away keeps its RCS history under the old name.
         (let (committed-flag)
           (dolist (path paths)
             (when (and (file-exists-p path) (mbork-tasks--rcs-ci path message))
               (setq committed-flag t)))
           committed-flag))
        ('git (mbork-tasks--git-commit dir paths message))
        (_ (mbork-tasks--err "warning: not committed: %s has no RCS/ and is not %s"
                             (abbreviate-file-name dir) "the top of a Git repository")
           nil)))))

(defun mbork-tasks--deleted-notes ()
  "The notes files of the task directory that Git tracks but that are gone.
Nil unless the task directory is a Git repository."
  (when (eq (mbork-tasks--vcs mbork-tasks--dir) 'git)
    (let ((default-directory mbork-tasks--dir))
      (mapcar #'expand-file-name
              (split-string (or (mbork-tasks--git "ls-files" "--deleted" "-z" "--" "notes")
                                "")
                            "\0" t)))))

;;;; States and moves

(defconst mbork-tasks-transitions
  '(("TODO" ("WAITING") nil)
    ("STARTED" ("TODO" "IN-REVIEW" "WAITING") ("IN-REVIEW"))
    ("IN-REVIEW" ("STARTED" "WAITING") nil)
    ("WAITING" ("TODO" "STARTED" "IN-REVIEW") t)
    ("DONE" ("STARTED" "IN-REVIEW") nil)
    ("CANCELED" ("TODO" "STARTED" "IN-REVIEW" "WAITING") t))
  "The allowed transitions: (TARGET SOURCES NOTE).
NOTE says when a note is required: t always, or a list of the sources
from which it is (STARTED from IN-REVIEW: the reviewer's reason).")

(defun mbork-tasks--note-required-p (old new)
  "Non-nil when going from state OLD to NEW requires a note."
  (let ((note (nth 2 (assoc new mbork-tasks-transitions))))
    (or (eq note t) (member old note))))

(defun mbork-tasks--targets (old)
  "The states a task in state OLD may go to."
  (seq-filter (lambda (new) (member old (nth 1 (assoc new mbork-tasks-transitions))))
              (mapcar #'car mbork-tasks-transitions)))

(defun mbork-tasks--log-state (task new old &optional note)
  "Log TASK's change from state OLD to NEW, with NOTE, in its LOGBOOK.
The line is the one Org writes itself, newest first; Org writes it from
`post-command-hook', which never runs in batch, so it is written here."
  (mbork-tasks--at task
    (let ((org-log-into-drawer t))
      (goto-char (org-log-beginning t)))
    (insert (format "- State %-12s from %-12s %s"
                    (format "\"%s\"" new) (format "\"%s\"" old) (mbork-tasks--stamp)))
    (when note
      (insert " \\\\\n"
              (mapconcat (lambda (line) (concat "  " line))
                         (split-string (string-trim note) "\n") "\n")))
    (insert "\n")))

(defun mbork-tasks--subtree-text (task)
  "The whole Org text of TASK."
  (mbork-tasks--at task
    (buffer-substring-no-properties (point) (mbork-tasks--subtree-end))))

(defun mbork-tasks--move (task target)
  "Move TASK to the end of the * Tasks section of the file TARGET.
Return the task as it is after the move."
  (let ((text (mbork-tasks--subtree-text task)))
    (mbork-tasks--at task
      (delete-region (point) (mbork-tasks--subtree-end)))
    (let ((start (mbork-tasks--append-task target text)))
      (with-current-buffer (mbork-tasks--buffer target)
        (save-excursion
          (goto-char start)
          (mbork-tasks--task-at-point target))))))

(defun mbork-tasks--task-branch-p (branch id)
  "Non-nil when BRANCH is named after the task ID.
That is t42, or t42 followed by -, _ or /, in any case."
  (string-match-p (concat "\\`" (regexp-quote (downcase id)) "\\([-_/]\\|\\'\\)")
                  (downcase branch)))

(defun mbork-tasks--numstat-size (numstat)
  "The lines added and deleted in the output NUMSTAT of git diff --numstat.
A binary file, shown with - for both, counts as nothing."
  (apply #'+ (mapcar (lambda (line)
                       (pcase (split-string line "\t")
                         (`(,added ,deleted . ,_)
                          (+ (string-to-number added) (string-to-number deleted)))
                         (_ 0)))
                     (split-string numstat "\n" t))))

(defun mbork-tasks--untracked-size ()
  "The lines of the files Git does not track and does not ignore.
Run in the root of the work tree.  As git diff --numstat counts them, a
binary file (one holding a NUL byte) counts as nothing and a symlink as
one line.  Anything else that is not a regular file -- a nested
repository, listed as DIR/, a FIFO -- counts as nothing, and is never
read."
  (let ((files (split-string (or (mbork-tasks--git "ls-files" "--others"
                                                   "--exclude-standard" "-z")
                                 "")
                             "\0" t)))
    (apply #'+ (mapcar (lambda (file)
                         (cond
                          ((file-symlink-p file) 1)
                          ((not (file-regular-p file)) 0)
                          (t
                           (with-temp-buffer
                             (insert-file-contents-literally file)
                             (goto-char (point-min))
                             (if (search-forward "\0" nil t)
                                 0
                               (count-lines (point-min) (point-max)))))))
                       files))))

(defun mbork-tasks--diff-size (id &optional merged-is-done-flag)
  "The lines changed for task ID, or why they cannot be measured.
They can when the current repository -- the project, not a task
repository -- is on a branch named after ID: the lines added and deleted
since it left main or master, uncommitted changes and new files not yet
added included.  With MERGED-IS-DONE-FLAG, a branch merged into main or
master already is not measured: what it changes is in the base now, so
only what is left uncommitted would count."
  (let ((root (mbork-tasks--repo-root default-directory)))
    (cond
     ((null root) "not in a Git repository")
     ((file-equal-p root mbork-tasks--dir) "run from the task repository, not the project")
     (t
      (let* ((default-directory root)
             (branch (or (mbork-tasks--git "rev-parse" "--abbrev-ref" "HEAD") "")))
        (if (not (mbork-tasks--task-branch-p branch id))
            (format "on branch %s, not %s's" branch id)
          (let* ((base (seq-find (lambda (name)
                                   (mbork-tasks--git "rev-parse" "--verify" "--quiet" name))
                                 '("main" "master")))
                 (fork (and base (mbork-tasks--git "merge-base" base "HEAD")))
                 (numstat (and fork (mbork-tasks--git "diff" "--numstat" fork))))
            (cond
             ((null base) "no main or master branch to compare with")
             ((null numstat) (format "git cannot compare %s with %s" branch base))
             (t
              ;; With HEAD in the base, the fork is HEAD, and the size
              ;; would count only what is uncommitted.
              (if (and merged-is-done-flag
                       (mbork-tasks--git "merge-base" "--is-ancestor" "HEAD" base))
                  (format "%s is merged into %s already" branch base)
                (+ (mbork-tasks--numstat-size numstat)
                   (mbork-tasks--untracked-size))))))))))))

(defun mbork-tasks--measure (task state)
  "Record the lines changed for TASK, on its way to STATE.
SLOC_ACTUAL gets the size, and SLOC_MEASURED when and at which state it
was measured.  Return (SIZE . REMARK): the size and a remark for the
report, or (nil . REASON) when nothing could be measured.

On the way to DONE, a branch merged already is not measured, whatever
the task holds: with HEAD in the base, only what is uncommitted would
count.  A branch with no commits looks merged too, so work closed while
still uncommitted is not measured either; see `mbork-tasks--diff-size'."
  (let ((size (mbork-tasks--diff-size (plist-get task :id) (equal state "DONE"))))
    (if (stringp size)
        (cons nil size)
      (mbork-tasks--at task
        (org-entry-put nil "SLOC_ACTUAL" (number-to-string size))
        (org-entry-put nil "SLOC_MEASURED" (format "%s at %s" (mbork-tasks--stamp) state)))
      (cons size (format "SLOC_ACTUAL %d" size)))))

(defun mbork-tasks--transition (task new note)
  "Move TASK to state NEW, logging NOTE; return a remark for the report.
Besides the keyword and the log line: STARTED assigns a task to the
caller when it has no assignee; any open state but TODO promotes a task
from the backlog, which holds only TODO tasks; IN-REVIEW records
SLOC_ACTUAL, or says why it cannot; DONE records it again on the
task's branch, unless that is merged into the base already;
DONE and CANCELED add a CLOSED line and move the task to CLOSED.org."
  (let ((old (plist-get task :state))
        remarks)
    (mbork-tasks--rewrite-headline task :state new)
    (mbork-tasks--log-state task new old note)
    (pcase new
      ("STARTED"
       (unless (mbork-tasks--prop task "ASSIGNEE")
         (let ((me (mbork-tasks--identity)))
           (mbork-tasks--at task (org-entry-put nil "ASSIGNEE" me))
           (push (format "assigned to %s" me) remarks))))
      ("IN-REVIEW"
       (pcase-let ((`(,size . ,remark) (mbork-tasks--measure task new)))
         (push (if size remark (concat "SLOC_ACTUAL not measured: " remark)) remarks)))
      ((or "DONE" "CANCELED")
       ;; After a merge, DONE is usually set off the branch, or on a
       ;; branch merged already: then the size measured at IN-REVIEW
       ;; stands, and nothing is said.
       (when (equal new "DONE")
         (pcase-let ((`(,size . ,remark) (mbork-tasks--measure task new)))
           (when size
             (push remark remarks))))
       (mbork-tasks--at task (org-add-planning-info 'closed (mbork-tasks--now)))
       (mbork-tasks--move task "CLOSED.org")
       (push "moved to CLOSED.org" remarks)))
    ;; Last, since a move leaves TASK's position stale.
    (when (and (equal (plist-get task :file) "BACKLOG.org")
               (member new mbork-tasks-open-states)
               (not (member new (cdr (assoc "BACKLOG.org" mbork-tasks-file-states)))))
      (mbork-tasks--move task "TODO.org")
      (push "moved to TODO.org" remarks))
    (if remarks (format " (%s)" (string-join (nreverse remarks) "; ")) "")))

;;;; Output

(defun mbork-tasks--task-line (task)
  "TASK on one line, in the columns of column view.
The columns: ID, state, priority, assignee, title."
  (format "%-5s %-9s %-4s %-8s %s"
          (or (plist-get task :id) "?")
          (or (plist-get task :state) "?")
          (if (plist-get task :priority) (format "[#%c]" (plist-get task :priority)) "")
          (or (mbork-tasks--prop task "ASSIGNEE") "-")
          (plist-get task :title)))

(defconst mbork-tasks-state-line-re
  (concat "- State \"\\([^\"]+\\)\" +from \"\\([^\"]*\\)\" +"
          "\\[[^]]+\\]\\( \\\\\\\\\\)?$")
  "A LOGBOOK line of a state change, from its dash.
The groups: the new state, the old one, and the backslashes that say a
note follows.")

(defun mbork-tasks--last-log (task)
  "The newest state change in TASK's LOGBOOK: (NEW OLD NOTE), or nil.
NOTE is nil when the entry has none.  The newest is the first State
line of the drawer, which may come after other lines: Emacs puts its
CLOCK lines on top too."
  (mbork-tasks--at task
    (let ((end (mbork-tasks--subtree-end)))
      (when (re-search-forward "^[ \t]*:LOGBOOK:[ \t]*$" end t)
        (when (re-search-forward
               (concat "^\\(?:[ \t]*:END:[ \t]*$\\|" mbork-tasks-state-line-re "\\)")
               end t)
          (goto-char (match-beginning 0)))
        (when (looking-at (concat "^" mbork-tasks-state-line-re))
          (let ((new (match-string-no-properties 1))
                (old (match-string-no-properties 2))
                (note-flag (match-beginning 3))
                lines)
            (forward-line 1)
            (while (and note-flag (looking-at "^  \\(.*\\)$"))
              (push (match-string-no-properties 1) lines)
              (forward-line 1))
            (list new old (and lines (string-join (nreverse lines) "\n")))))))))

(defun mbork-tasks--open-blockers (task tasks)
  "The IDs in TASK's BLOCKED_BY that name a task among TASKS not closed yet."
  (seq-filter (lambda (id)
                (seq-some (lambda (other)
                            (member (plist-get other :state) mbork-tasks-open-states))
                          (mbork-tasks--tasks-with-id id tasks)))
              (mbork-tasks--blockers task)))

;;;; Notes

;; A task's notes file, notes/<ID>.org, has two sections.  * Current is
;; the state of mind now -- next step, open questions, live decisions --
;; with WRAPPED and WRAPPED_BY saying when and by whom it was written; each
;; wrap replaces it.  * History holds every earlier Current, newest first,
;; under a headline with its stamp and author.

(defun mbork-tasks--notes-file (id)
  "The notes file of the task ID."
  (expand-file-name (concat "notes/" id ".org") mbork-tasks--dir))

(defun mbork-tasks--notes-skeleton (task)
  "The text of a new notes file for TASK."
  (format "#+TITLE: %s %s\n* Current\n* History\n"
          (plist-get task :id) (plist-get task :title)))

(defun mbork-tasks--notes-current ()
  "The Current section of the notes buffer: (STAMP AUTHOR TEXT), or nil.
STAMP and AUTHOR are nil when Current was never written."
  (let ((bounds (mbork-tasks--section-bounds "Current")))
    (when bounds
      (org-with-wide-buffer
       (goto-char (car bounds))
       (let ((stamp (org-entry-get nil "WRAPPED"))
             (author (org-entry-get nil "WRAPPED_BY"))
             (text (buffer-substring-no-properties
                    (progn (org-end-of-meta-data t) (min (point) (cdr bounds)))
                    (cdr bounds))))
         (list stamp author text))))))

(defun mbork-tasks--wrap-notes (task text me)
  "Make TEXT the Current of TASK's notes, by ME; keep the old one in History."
  (let ((path (mbork-tasks--notes-file (plist-get task :id))))
    (mbork-tasks--with-file-buffer path
      (when (= (buffer-size) 0)
        (insert (mbork-tasks--notes-skeleton task))
        (org-mode))
      (pcase-let ((`(,stamp ,author ,old) (or (mbork-tasks--notes-current)
                                              (mbork-tasks--fail 1 "%s has no * Current"
                                                                 path))))
        ;; A Current written by hand, with no WRAPPED stamp, is kept
        ;; too, under a ? for the stamp.
        (when (or stamp (not (string-blank-p old)))
          (let ((history (or (mbork-tasks--section-bounds "History")
                             (mbork-tasks--fail 1 "%s has no * History" path))))
            (goto-char (car history))
            (forward-line 1)
            ;; * History as the last line, with no newline after it.
            (unless (bolp)
              (insert "\n"))
            (insert "** " (or stamp "?") " " (or author "?") "\n" old)
            (unless (bolp)
              (insert "\n")))))
      (let ((current (mbork-tasks--section-bounds "Current")))
        (delete-region (car current) (cdr current))
        (goto-char (car current))
        (insert "* Current\n"
                (mbork-tasks--property-drawer `(("WRAPPED" . ,(mbork-tasks--stamp))
                                                ("WRAPPED_BY" . ,me)))
                text))
      (make-directory (file-name-directory path) t)
      (mbork-tasks--write-buffer)
      (push path mbork-tasks--written))))

(defun mbork-tasks--read-notes (path)
  "The Current of the notes file PATH: (STAMP AUTHOR TEXT), or nil."
  (when (file-exists-p path)
    (mbork-tasks--with-file-buffer path
      (mbork-tasks--notes-current))))

(defun mbork-tasks--notes-files ()
  "The notes files of the task directory."
  (let ((dir (expand-file-name "notes" mbork-tasks--dir)))
    (and (file-directory-p dir)
         (directory-files dir t "\\`[^.#].*\\.org\\'"))))

(defun mbork-tasks--last-wrapped (me)
  "The ID of the task whose notes ME wrapped most recently, or nil."
  (let (best best-stamp)
    (dolist (path (mbork-tasks--notes-files))
      (pcase-let ((`(,stamp ,author ,_) (mbork-tasks--read-notes path)))
        (when (and stamp (equal author me)
                   (or (null best-stamp) (string> stamp best-stamp)))
          (setq best (file-name-base path)
                best-stamp stamp))))
    best))

;;;; Commands

(defconst mbork-tasks-init-options '("--project")
  "The options of `init' taking a value.")

(defun mbork-tasks-cmd-init (args)
  "Create the three task files, and commit them.
They go in the directory in ARGS, or else in tasks/ in the repository's
private directory -- $USER.local/ when there is none yet.  They go to
Git when the directory is the top of a Git work tree, else to RCS,
creating RCS/.

Each file's #+TITLE: line names the project: the value of --project,
or else the name of the directory at the root of the Git repository
holding the task directory, or of the task directory itself outside
any.  The name is kept there only: no command reads it, the lint does
not check that the three files agree, and renaming the project means
editing the three lines by hand."
  (pcase-let* ((`(,options . ,positional)
                (mbork-tasks--parse-options args mbork-tasks-init-options))
               (project-option (cdr (assoc "--project" options))))
    (when (cdr positional)
      (mbork-tasks--usage-error "init"))
    (when project-option
      (mbork-tasks--check-one-line project-option "the project name")
      (when (string-empty-p (string-trim project-option))
        (mbork-tasks--fail 1 "--project needs a name")))
    (mbork-tasks--init (car positional) (and project-option (string-trim project-option)))))

(defun mbork-tasks--init (dir-arg project-option)
  "Create and commit the task files in DIR-ARG, for PROJECT-OPTION.
Either may be nil; see `mbork-tasks-cmd-init'."
  (let* ((dir (file-name-as-directory
               (if dir-arg
                   (expand-file-name dir-arg)
                 (let ((root (or (mbork-tasks--repo-root default-directory)
                                 (mbork-tasks--fail 1 "not in a Git repository; %s"
                                                    "say where: mbork-tasks init DIR"))))
                   (expand-file-name
                    "tasks"
                    (or (mbork-tasks--private-dir default-directory)
                        (expand-file-name (concat (user-login-name) ".local") root)))))))
         (existing (seq-filter (lambda (name) (file-exists-p (expand-file-name name dir)))
                               mbork-tasks-file-names))
         (project (or project-option
                      (file-name-nondirectory
                       (directory-file-name (or (mbork-tasks--repo-root dir) dir))))))
    (when existing
      (mbork-tasks--fail 1 "%s already holds %s" (abbreviate-file-name dir)
                         (string-join existing ", ")))
    (mbork-tasks--check-one-line project "the project name")
    (make-directory dir t)
    (let ((template (mbork-tasks--file-string mbork-tasks-template)))
      (dolist (name mbork-tasks-file-names)
        (let ((text template))
          ;; The project last, so that nothing in its name is taken for a
          ;; placeholder.
          (dolist (pair `(("{{TITLE}}" . ,(cdr (assoc name mbork-tasks-file-titles)))
                          ("{{ROLE}}" . ,(cdr (assoc name mbork-tasks-file-roles)))
                          ("{{USER}}" . ,(user-login-name))
                          ("{{PROJECT}}" . ,project)))
            (setq text (string-replace (car pair) (cdr pair) text)))
          (with-temp-buffer
            (insert text)
            (mbork-tasks--write-buffer (expand-file-name name dir))))))
    (unless (mbork-tasks--git-top-p dir)
      (make-directory (expand-file-name "RCS" dir) t)
      (let ((default-directory dir))
        (when (and (mbork-tasks--git "rev-parse" "--show-toplevel")
                   (mbork-tasks--call "git" "check-ignore" "--quiet" "."))
          (mbork-tasks--err "warning: Git does not ignore %s; %s" (abbreviate-file-name dir)
                            "add its private directory to .git/info/exclude"))))
    (let ((report (format "Created %s in %s" (string-join mbork-tasks-file-names ", ")
                          (abbreviate-file-name dir))))
      (mbork-tasks--out "%s" report)
      (mbork-tasks--commit (mapcar (lambda (name) (expand-file-name name dir))
                                   mbork-tasks-file-names)
                           report dir))
    nil))

(defun mbork-tasks-cmd-lint (_args)
  "Check every invariant of the task files; exit 1 on errors."
  (mbork-tasks--with-files
    (let ((findings (mbork-tasks--lint)))
      (dolist (finding findings)
        (mbork-tasks--out "%s" (mbork-tasks--format-finding finding)))
      (unless findings
        (mbork-tasks--out "Lint: clean"))
      (if (mbork-tasks--errors findings) 1 0))))

(defconst mbork-tasks-add-options
  `("--priority" ,@(mapcar #'car mbork-tasks-add-property-options) "--tags" "--body")
  "The options of `mbork-tasks add' that take a value.")

(defconst mbork-tasks-add-flags '("--todo")
  "The options of `mbork-tasks add' that take none.")

(defun mbork-tasks-cmd-add (args)
  "Add a task to the backlog, or with --todo to TODO.org; print its ID."
  (pcase-let* ((`(,options . ,words)
                (mbork-tasks--parse-options args mbork-tasks-add-options
                                            mbork-tasks-add-flags))
               (title (string-trim (string-join words " "))))
    (when (string-empty-p title)
      (mbork-tasks--usage-error "add"))
    (mbork-tasks--check-title title)
    (mbork-tasks--with-files
      (mbork-tasks--require-clean)
      (let* ((file (if (assoc "--todo" options) "TODO.org" "BACKLOG.org"))
             (id (mbork-tasks--next-id))
             (option (lambda (name) (cdr (assoc name options))))
             (priority (and (funcall option "--priority")
                            (mbork-tasks--check-priority (funcall option "--priority"))))
             (tags (and (funcall option "--tags")
                        (mbork-tasks--normalize-tags (funcall option "--tags"))))
             (body (if (funcall option "--body")
                       (mbork-tasks--read-text-file (funcall option "--body") "a description")
                     ""))
             (properties
              (append (list (cons "CREATED" (mbork-tasks--stamp))
                            (cons "CREATED_BY" (mbork-tasks--identity)))
                      (delq nil
                            (mapcar (lambda (pair)
                                      (let ((value (funcall option (car pair))))
                                        (and value
                                             (cons (cdr pair)
                                                   (mbork-tasks--check-property
                                                    (cdr pair) value)))))
                                    mbork-tasks-add-property-options))))
             (start (mbork-tasks--append-task
                     file
                     (concat (mbork-tasks--headline-text "TODO" priority id title tags) "\n"
                             (mbork-tasks--property-drawer properties)
                             body))))
        (when tags
          (with-current-buffer (mbork-tasks--buffer file)
            (save-excursion
              (goto-char start)
              (org-align-tags))))
        (mbork-tasks--write "Added %s to %s" id file)))))

(defun mbork-tasks-cmd-show (args)
  "Print a task, wherever it is, and its notes file if it has one."
  (unless (= (length args) 1)
    (mbork-tasks--usage-error "show"))
  (mbork-tasks--with-files
    (let* ((task (mbork-tasks--find (car args)))
           (notes (mbork-tasks--notes-file (plist-get task :id))))
      (mbork-tasks--out "%s in %s" (plist-get task :id) (mbork-tasks--where task))
      (princ (mbork-tasks--subtree-text task))
      (when (file-exists-p notes)
        (mbork-tasks--out "Notes: %s" (file-relative-name notes))))))

(defun mbork-tasks-cmd-body (args)
  "Print the description of a task."
  (unless (= (length args) 1)
    (mbork-tasks--usage-error "body"))
  (mbork-tasks--with-files
    (princ (mbork-tasks--body (mbork-tasks--find (car args))))))

(defun mbork-tasks-cmd-set-body (args)
  "Replace the description of a task with the contents of a file."
  (unless (= (length args) 2)
    (mbork-tasks--usage-error "set-body"))
  (let ((file (expand-file-name (nth 1 args))))
    (mbork-tasks--with-files
      (mbork-tasks--require-clean)
      (let ((task (mbork-tasks--find (car args))))
        (mbork-tasks--set-body task (mbork-tasks--read-text-file file "a description"))
        (mbork-tasks--write "Updated the description of %s" (plist-get task :id))))))

(defun mbork-tasks-cmd-set (args)
  "Set a task's title, priority, tags, SCHEDULED, DEADLINE or a property.
An empty or missing value removes it."
  (unless (>= (length args) 2)
    (mbork-tasks--usage-error "set"))
  (let ((field (nth 1 args))
        (value (string-trim (string-join (nthcdr 2 args) " "))))
    (mbork-tasks--check-one-line value "the value")
    (mbork-tasks--with-files
      (mbork-tasks--require-clean)
      (let* ((task (mbork-tasks--find (car args)))
             (id (plist-get task :id))
             (empty-flag (string-empty-p value)))
        (pcase (downcase field)
          ("title"
           (when empty-flag
             (mbork-tasks--fail 1 "a task needs a title"))
           (mbork-tasks--check-title value)
           (mbork-tasks--rewrite-headline task :title value))
          ("priority"
           (mbork-tasks--rewrite-headline
            task :priority (if (or empty-flag (equal (downcase value) "none"))
                               nil
                             (mbork-tasks--check-priority value))))
          ("tags"
           (mbork-tasks--rewrite-headline task :tags (mbork-tasks--normalize-tags value)))
          ((and (or "scheduled" "deadline") kind)
           (let ((what (intern kind)))
             (mbork-tasks--at task
               (if empty-flag
                   (org-add-planning-info nil nil what)
                 (org-add-planning-info what (mbork-tasks--check-date value kind))))))
          (_
           (let ((property (mbork-tasks--property-name field)))
             (if empty-flag
                 (progn
                   (mbork-tasks--check-settable property)
                   (mbork-tasks--at task (org-entry-delete nil property)))
               (let ((checked (mbork-tasks--check-property property value)))
                 (mbork-tasks--at task (org-entry-put nil property checked)))))))
        (mbork-tasks--write "%s %s of %s" (if empty-flag "Removed" "Set") field id)))))

(defun mbork-tasks-cmd-state (args)
  "Move a task to another state; with no state, print where it may go."
  (unless args
    (mbork-tasks--usage-error "state"))
  (mbork-tasks--with-files
    (let* ((task (mbork-tasks--find (car args)))
           (id (plist-get task :id))
           (old (plist-get task :state))
           (targets (mbork-tasks--targets old)))
      (if (null (cdr args))
          (mbork-tasks--out "%s %s -> %s" id old
                            (if targets
                                (mapconcat (lambda (new)
                                             (if (mbork-tasks--note-required-p old new)
                                                 (concat new " (note)")
                                               new))
                                           targets ", ")
                              "nothing"))
        (let* ((new (upcase (nth 1 args)))
               (note-text (string-trim (string-join (nthcdr 2 args) " ")))
               (note (unless (string-empty-p note-text) note-text)))
          (when note
            (mbork-tasks--check-text note "the note" "a LOGBOOK"))
          (unless (assoc new mbork-tasks-transitions)
            (mbork-tasks--fail 1 "no state %s; the states are %s" new
                               (string-join (mapcar #'car mbork-tasks-transitions) ", ")))
          (when (equal new old)
            (mbork-tasks--fail 1 "%s is %s already" id old))
          (unless (member new targets)
            (mbork-tasks--fail 1 "%s cannot go from %s to %s; from %s it may go to %s"
                               id old new old
                               (if targets (string-join targets ", ") "nothing")))
          (when (and (mbork-tasks--note-required-p old new) (null note))
            (mbork-tasks--fail 1 "%s from %s needs a note: mbork-tasks state %s %s NOTE"
                               new old id new))
          (mbork-tasks--require-clean)
          (let ((remark (mbork-tasks--transition task new note)))
            (mbork-tasks--write "%s: %s -> %s%s" id old new remark)))))))

(defun mbork-tasks-cmd-promote (args)
  "Move a task from the backlog to TODO.org."
  (unless (= (length args) 1)
    (mbork-tasks--usage-error "promote"))
  (mbork-tasks--with-files
    (mbork-tasks--require-clean)
    (let ((task (mbork-tasks--find (car args))))
      (unless (equal (plist-get task :file) "BACKLOG.org")
        (mbork-tasks--fail 1 "%s is in %s, not in the backlog"
                           (plist-get task :id) (plist-get task :file)))
      (mbork-tasks--move task "TODO.org")
      (mbork-tasks--write "Promoted %s to TODO.org" (plist-get task :id)))))

(defun mbork-tasks-cmd-demote (args)
  "Move a task from TODO.org to the backlog, back in state TODO."
  (unless (= (length args) 1)
    (mbork-tasks--usage-error "demote"))
  (mbork-tasks--with-files
    (mbork-tasks--require-clean)
    (let* ((task (mbork-tasks--find (car args)))
           (old (plist-get task :state)))
      (unless (equal (plist-get task :file) "TODO.org")
        (mbork-tasks--fail 1 "%s is in %s, not in TODO.org"
                           (plist-get task :id) (plist-get task :file)))
      (unless (equal old "TODO")
        (mbork-tasks--rewrite-headline task :state "TODO")
        (mbork-tasks--log-state task "TODO" old "moved to the backlog"))
      (mbork-tasks--move task "BACKLOG.org")
      (mbork-tasks--write "Demoted %s to BACKLOG.org%s" (plist-get task :id)
                          (if (equal old "TODO") "" (format " (%s -> TODO)" old))))))

(defun mbork-tasks-cmd-status (args)
  "Print the board.
That is the tasks of TODO.org by state, the other files' counts, and
how many lint findings there are."
  (when args
    (mbork-tasks--usage-error "status"))
  (mbork-tasks--with-files
    (let* ((tasks (mbork-tasks--all-tasks))
           (current (mbork-tasks--file-tasks "TODO.org"))
           (findings (mbork-tasks--lint))
           (errors (length (mbork-tasks--errors findings))))
      (mbork-tasks--out "TODO.org: %d of at most %d tasks" (length current)
                        (mbork-tasks--wip-limit))
      (dolist (state '("STARTED" "IN-REVIEW" "WAITING" "TODO"))
        (dolist (task current)
          (when (equal (plist-get task :state) state)
            (let ((blockers (mbork-tasks--open-blockers task tasks))
                  (log (mbork-tasks--last-log task))
                  remarks)
              (when (and (equal state "WAITING") (nth 2 log))
                (push (concat "waiting: " (car (split-string (nth 2 log) "\n"))) remarks))
              (when blockers
                (push (concat "blocked by " (string-join blockers " ")) remarks))
              (mbork-tasks--out "  %s%s" (mbork-tasks--task-line task)
                                (if remarks
                                    (format "  (%s)" (string-join (nreverse remarks) "; "))
                                  ""))))))
      (mbork-tasks--out "BACKLOG.org: %d tasks; CLOSED.org: %d tasks"
                        (length (mbork-tasks--file-tasks "BACKLOG.org"))
                        (length (mbork-tasks--file-tasks "CLOSED.org")))
      (when findings
        (mbork-tasks--out "Lint: %d error(s), %d warning(s); see `mbork-tasks lint'"
                          errors (- (length findings) errors))))))

(defun mbork-tasks--todo-order (tasks)
  "TASKS sorted by deadline, then priority, then position in their file."
  (seq-sort-by (lambda (task)
                 (let ((deadline (mbork-tasks--at task (org-entry-get nil "DEADLINE"))))
                   (list (if deadline
                             (float-time (org-time-string-to-time deadline))
                           1.0e+INF)
                         (or (plist-get task :priority) org-priority-default)
                         (plist-get task :pos))))
               (lambda (a b)
                 (cond ((/= (nth 0 a) (nth 0 b)) (< (nth 0 a) (nth 0 b)))
                       ((/= (nth 1 a) (nth 1 b)) (< (nth 1 a) (nth 1 b)))
                       (t (< (nth 2 a) (nth 2 b)))))
               tasks))

(defun mbork-tasks--next (me count)
  "The next COUNT tasks for ME, each as (TASK . REASON)."
  (let* ((tasks (mbork-tasks--all-tasks))
         (solo-flag (<= (length (mbork-tasks--assignees)) 1))
         (ready (seq-filter (lambda (task)
                              (and (member (plist-get task :state) mbork-tasks-open-states)
                                   (not (mbork-tasks--open-blockers task tasks))
                                   (member (mbork-tasks--prop task "ASSIGNEE") (list nil me))))
                            tasks))
         (in-file (lambda (file state)
                    (seq-filter (lambda (task)
                                  (and (equal (plist-get task :file) file)
                                       (equal (plist-get task :state) state)))
                                ready)))
         (started (funcall in-file "TODO.org" "STARTED"))
         (rework (seq-filter (lambda (task)
                               (equal (cadr (mbork-tasks--last-log task)) "IN-REVIEW"))
                             started))
         ;; To review: alone, your own tasks (the agent wrote them); in a
         ;; team, the others'.
         (review (seq-filter (lambda (task)
                               (and (equal (plist-get task :state) "IN-REVIEW")
                                    (or solo-flag
                                        (not (equal (mbork-tasks--prop task "ASSIGNEE") me)))))
                             tasks))
         (result
          (append
           (mapcar (lambda (task)
                     (let ((note (nth 2 (mbork-tasks--last-log task))))
                       (cons task (if note
                                      (concat "rework: " (car (split-string note "\n")))
                                    "rework after review"))))
                   rework)
           (mapcar (lambda (task) (cons task "to review")) review)
           (mapcar (lambda (task) (cons task "in progress"))
                   (seq-difference started rework))
           (mapcar (lambda (task) (cons task "next in TODO.org"))
                   (mbork-tasks--todo-order (funcall in-file "TODO.org" "TODO")))
           (mapcar (lambda (task) (cons task "backlog"))
                   (mbork-tasks--todo-order (funcall in-file "BACKLOG.org" "TODO"))))))
    (seq-take result count)))

(defun mbork-tasks-cmd-next (args)
  "Print the next tasks to work on, and why each was chosen."
  (pcase-let* ((`(,options . ,positional) (mbork-tasks--parse-options args '("-n")))
               (count-string (or (cdr (assoc "-n" options)) "3")))
    (unless (string-match-p "\\`[1-9][0-9]*\\'" count-string)
      (mbork-tasks--fail 1 "-n needs a positive number, not %s" count-string))
    (when (cdr positional)
      (mbork-tasks--usage-error "next"))
    (mbork-tasks--with-files
      (let ((me (or (car positional) (mbork-tasks--identity))))
        (unless (member me (mbork-tasks--assignees))
          (mbork-tasks--fail 1 "%s is not in ASSIGNEE_ALL" me))
        (let ((next (mbork-tasks--next me (string-to-number count-string))))
          (if (null next)
              (mbork-tasks--out "Nothing ready for %s" me)
            (dolist (entry next)
              (mbork-tasks--out "%s  (%s)" (mbork-tasks--task-line (car entry))
                                (cdr entry)))))))))

(defun mbork-tasks-cmd-wrap (args)
  "Make a file the Current of a task's notes, keeping the old one in History."
  (unless (= (length args) 2)
    (mbork-tasks--usage-error "wrap"))
  (let ((file (expand-file-name (nth 1 args))))
    (mbork-tasks--with-files
      (mbork-tasks--require-clean)
      (let ((task (mbork-tasks--find (car args)))
            (text (mbork-tasks--read-text-file file "notes"))
            (me (mbork-tasks--identity)))
        (when (string-empty-p text)
          (mbork-tasks--fail 1 "%s is empty; nothing to wrap" file))
        (mbork-tasks--wrap-notes task text me)
        (mbork-tasks--write "Wrapped %s in %s" (plist-get task :id)
                            (file-relative-name (mbork-tasks--notes-file
                                                 (plist-get task :id))))))))

(defun mbork-tasks-cmd-resume (args)
  "Print a task and the Current of its notes.
The task is the one given, or else the one the caller wrapped last."
  (when (cdr args)
    (mbork-tasks--usage-error "resume"))
  (mbork-tasks--with-files
    (let* ((id (if args
                   (mbork-tasks--normalize-id (car args))
                 (let ((me (mbork-tasks--identity)))
                   (or (mbork-tasks--last-wrapped me)
                       (mbork-tasks--fail 1 "%s has wrapped no task yet" me)))))
           (task (mbork-tasks--find id))
           (notes (mbork-tasks--read-notes (mbork-tasks--notes-file id))))
      (mbork-tasks--out "%s  (%s)" (mbork-tasks--task-line task) (mbork-tasks--where task))
      (mbork-tasks--out "\nDescription:")
      (princ (mbork-tasks--body task))
      (if (nth 0 notes)
          (progn
            (mbork-tasks--out "\nCurrent, wrapped %s by %s:" (nth 0 notes) (nth 1 notes))
            (princ (nth 2 notes)))
        (mbork-tasks--out "\nNo notes yet.")))))

(defconst mbork-tasks-duplicate-re (concat "\\`" mbork-tasks-id-re " is also at ")
  "The message of the lint's error about a duplicated ID.")

(defun mbork-tasks-cmd-renumber (args)
  "Give a task a new ID, the one given or else the next free one.
When several tasks share the ID given, the one added last gets the new
ID."
  (unless (<= 1 (length args) 2)
    (mbork-tasks--usage-error "renumber"))
  (mbork-tasks--with-files
    (mbork-tasks--require-clean mbork-tasks-duplicate-re)
    (let* ((old (mbork-tasks--normalize-id (car args)))
           (tasks (mbork-tasks--all-tasks))
           (same (mbork-tasks--tasks-with-id old tasks))
           (task (car (last (seq-sort-by (lambda (task) (or (mbork-tasks--prop task "CREATED") ""))
                                         #'string< same))))
           (new (if (cdr args) (mbork-tasks--normalize-id (nth 1 args)) (mbork-tasks--next-id)))
           (duplicated (cdr same))
           (mentions (seq-filter (lambda (other) (member old (mbork-tasks--blockers other)))
                                 tasks))
           (notes (mbork-tasks--notes-file old))
           remarks)
      (unless task
        (mbork-tasks--fail 1 "no task %s" old))
      (when (mbork-tasks--tasks-with-id new tasks)
        (mbork-tasks--fail 1 "%s exists already" new))
      (mbork-tasks--rewrite-headline task :id new)
      (cond ((and duplicated mentions)
             (push (format "BLOCKED_BY of %s names %s: check which task it means"
                           (mapconcat (lambda (other) (plist-get other :id)) mentions ", ")
                           old)
                   remarks))
            (mentions
             (dolist (other mentions)
               (let ((blockers (mapcar (lambda (id) (if (equal id old) new id))
                                       (mbork-tasks--blockers other))))
                 (mbork-tasks--at other
                   (org-entry-put nil "BLOCKED_BY" (string-join blockers " ")))))
             (push (format "BLOCKED_BY updated in %s"
                           (mapconcat (lambda (other) (plist-get other :id)) mentions ", "))
                   remarks)))
      (when (file-exists-p notes)
        (if duplicated
            (push (format "%s left alone: check which task it belongs to"
                          (file-relative-name notes))
                  remarks)
          (let ((target (mbork-tasks--notes-file new)))
            (mbork-tasks--check-unlocked notes)
            (rename-file notes target)
            (push notes mbork-tasks--written)
            (push target mbork-tasks--written)
            (push (format "notes moved to %s" (file-relative-name target)) remarks))))
      (mbork-tasks--write "Renumbered %s to %s (%s)%s" old new (mbork-tasks--where task)
                          (if remarks (format "; %s" (string-join (nreverse remarks) "; ")) "")))))

(defun mbork-tasks-cmd-commit (args)
  "Commit hand edits of the task files and notes, once the lint passes.
Notes files deleted by hand are committed too, in a Git task directory;
under RCS, a deleted file keeps its history."
  (let ((message (string-trim (string-join args " "))))
    (mbork-tasks--with-files
      (mbork-tasks--require-clean)
      (let* ((files (mapcar (lambda (name) (expand-file-name name mbork-tasks--dir))
                            mbork-tasks-file-names))
             (paths (append files (mbork-tasks--notes-files) (mbork-tasks--deleted-notes)))
             (committed-flag (mbork-tasks--commit
                              paths (if (string-empty-p message) "Hand edits" message))))
        (mbork-tasks--out (if committed-flag "Committed the task files" "Nothing committed"))))))

(defconst mbork-tasks-set-fields '("title" "priority" "tags" "scheduled" "deadline")
  "The fields of `mbork-tasks set' besides properties.")

(defconst mbork-tasks-completion-shells '("bash" "zsh")
  "The shells `mbork-tasks completion' writes a script for.")

(defconst mbork-tasks-help-described "help:print the list of commands"
  "The help command, as zsh's completion describes it.")

(defun mbork-tasks--completion-lists ()
  "The lists the completion script completes from: (PLACEHOLDER . WORDS).
They come from the constants the commands use, so that the script never
falls out of step with them."
  (let ((described (mapcar (lambda (command) (concat (nth 0 command) ":" (nth 3 command)))
                           mbork-tasks-commands)))
    (list (cons "{{COMMANDS}}" (append (mapcar #'car mbork-tasks-commands) '("help")))
          (cons "{{COMMANDS_DESCRIBED}}" (append described (list mbork-tasks-help-described)))
          (cons "{{INIT_OPTIONS}}" mbork-tasks-init-options)
          (cons "{{ADD_OPTIONS}}" (append mbork-tasks-add-flags mbork-tasks-add-options))
          (cons "{{ADD_FLAGS}}" mbork-tasks-add-flags)
          (cons "{{ADD_VALUED}}" mbork-tasks-add-options)
          (cons "{{SET_FIELDS}}" (append mbork-tasks-set-fields mbork-tasks-known-properties))
          (cons "{{STATES}}" (mapcar #'car mbork-tasks-transitions))
          (cons "{{PRIORITIES}}" mbork-tasks-priorities)
          (cons "{{FILES}}" mbork-tasks-file-names)
          (cons "{{ID_RE}}" (list mbork-tasks-id-re))
          (cons "{{SHELLS}}" mbork-tasks-completion-shells))))

(defun mbork-tasks--zsh-quote (word)
  "WORD in single quotes, for zsh."
  (concat "'" (string-replace "'" "'\\''" word) "'"))

(defun mbork-tasks-cmd-completion (args)
  "Print the shell completion script, its lists filled in from the code.
In the bash script, the placeholders sit inside single quotes or are
plain words, and the words hold no character special there, so they go
in as they are; in the zsh one, they are array elements, and each word
is quoted."
  (unless (and (= (length args) 1) (member (car args) mbork-tasks-completion-shells))
    (mbork-tasks--usage-error "completion"))
  (let* ((shell (car args))
         (quote-flag (equal shell "zsh"))
         (path (expand-file-name (concat "completion." shell) mbork-tasks-directory))
         (script (mbork-tasks--file-string path)))
    (dolist (entry (mbork-tasks--completion-lists))
      (let ((words (if quote-flag (mapcar #'mbork-tasks--zsh-quote (cdr entry)) (cdr entry))))
        (setq script (string-replace (car entry) (string-join words " ") script))))
    (princ script)))

;;;; The CLI

(defconst mbork-tasks-commands
  `(("init" mbork-tasks-cmd-init "[--project NAME] [DIR]" "create the three task files")
    ("add" mbork-tasks-cmd-add "[OPTIONS] TITLE"
     "add a task to the backlog (--todo: to TODO.org)")
    ("show" mbork-tasks-cmd-show "ID" "print a task, wherever it is")
    ("body" mbork-tasks-cmd-body "ID" "print a task's description")
    ("set-body" mbork-tasks-cmd-set-body "ID FILE" "replace a task's description from FILE")
    ("set" mbork-tasks-cmd-set "ID FIELD [VALUE]"
     "set title, priority, tags, scheduled, deadline or a property")
    ("state" mbork-tasks-cmd-state "ID [STATE [NOTE]]"
     "change a task's state; with no state, show where it may go")
    ("promote" mbork-tasks-cmd-promote "ID" "move a task from the backlog to TODO.org")
    ("demote" mbork-tasks-cmd-demote "ID" "move a task from TODO.org to the backlog")
    ("status" mbork-tasks-cmd-status "" "the board: TODO.org by state, counts, lint")
    ("next" mbork-tasks-cmd-next "[-n N] [WHO]" "the next N tasks (3), and why each")
    ("wrap" mbork-tasks-cmd-wrap "ID FILE" "make FILE the current notes of a task")
    ("resume" mbork-tasks-cmd-resume "[ID]"
     "a task and its current notes (default: your last wrap)")
    ("lint" mbork-tasks-cmd-lint "" "check the task files; exit 1 on errors")
    ("commit" mbork-tasks-cmd-commit "[MESSAGE]" "lint, then commit hand edits")
    ("renumber" mbork-tasks-cmd-renumber "ID [NEW-ID]"
     "give a task (of a duplicate: the newer) a new ID")
    ("completion" mbork-tasks-cmd-completion ,(string-join mbork-tasks-completion-shells "|")
     "print the shell completion script"))
  "The commands: (NAME FUNCTION ARGUMENTS SUMMARY).")

(defun mbork-tasks--usage ()
  "Print the list of commands."
  (mbork-tasks--out "Usage: mbork-tasks COMMAND [ARGUMENTS]\n")
  (dolist (command mbork-tasks-commands)
    (mbork-tasks--out "  %-34s %s" (string-trim (concat (nth 0 command) " " (nth 2 command)))
                      (nth 3 command))))

(defun mbork-tasks-run (args)
  "Run the command in ARGS (a list of strings); return the exit code.
A command's function returns its exit code when it is an integer; any
other value means 0."
  (let ((command (assoc (car args) mbork-tasks-commands)))
    (condition-case err
        (cond ((member (car args) '(nil "help" "-h" "--help"))
               (mbork-tasks--usage)
               0)
              ((null command)
               (mbork-tasks--fail 1 "no command %s; see `mbork-tasks help'" (car args)))
              (t (let ((code (funcall (nth 1 command) (cdr args))))
                   (if (integerp code) code 0))))
      (mbork-tasks-error
       (mbork-tasks--err "mbork-tasks: %s" (nth 2 err))
       (nth 1 err))
      (error
       (mbork-tasks--err "mbork-tasks: %s" (error-message-string err))
       1))))

(defun mbork-tasks-cli ()
  "Run the command on the command line and exit with its code.
The wrapper script puts the arguments after \"--\", which keeps Emacs
from taking any of them for its own option; the \"--\" is dropped here."
  (let ((args command-line-args-left))
    (when (equal (car args) "--")
      (pop args))
    (setq command-line-args-left nil)
    (kill-emacs (mbork-tasks-run args))))

(provide 'mbork-tasks)

;;; mbork-tasks.el ends here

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
  '(("TODO.org" . ("TODO" "STARTED" "IN-REVIEW" "WAITING"))
    ("BACKLOG.org" . ("TODO"))
    ("CLOSED.org" . ("DONE" "CANCELED")))
  "The states each task file may hold.")

(defconst mbork-tasks-file-roles
  '(("TODO.org" . "This file, =TODO.org=, holds the work at hand.")
    ("BACKLOG.org" . "This file, =BACKLOG.org=, holds the tasks not taken up yet.")
    ("CLOSED.org" . "This file, =CLOSED.org=, holds the closed tasks."))
  "What the legend of each task file says the file is for.")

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

;;;; Errors and output

;; Commands report through these, never through `error': a failure carries
;; the exit code the CLI ends with -- 1 for a refused command or lint
;; errors, 2 for a file with unsaved changes.

(define-error 'mbork-tasks-error "mbork-tasks")

(defun mbork-tasks--fail (code format-string &rest args)
  "Stop the command with exit CODE and the message FORMAT-STRING with ARGS."
  (signal 'mbork-tasks-error (list code (apply #'format format-string args))))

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
The current directory when it holds the task files, else tasks/ in the
repository's private directory."
  (if (mbork-tasks--has-files-p default-directory)
      (file-name-as-directory (expand-file-name default-directory))
    (let ((private (mbork-tasks--private-dir default-directory)))
      (unless private
        (mbork-tasks--fail 1 "%s; see `mbork-tasks init'"
                           "no task files here, and no *.local directory at the repository root"))
      (let ((tasks (file-name-as-directory (expand-file-name "tasks" private))))
        (unless (mbork-tasks--has-files-p tasks)
          (mbork-tasks--fail 1 "no task files in %s; see `mbork-tasks init'"
                             (abbreviate-file-name tasks)))
        tasks))))

;;;; Loading and saving the files

(defvar mbork-tasks--dir nil
  "The task directory of the running command.")

(defvar mbork-tasks--buffers nil
  "Alist of (FILE-NAME . BUFFER), the task files of the running command.")

(defvar-local mbork-tasks--path nil
  "The file a task buffer was read from, and is written back to.")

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

(defun mbork-tasks--read-file (path)
  "A new Org buffer holding the contents of PATH."
  (mbork-tasks--check-unlocked path)
  (let ((buffer (generate-new-buffer
                 (format " *mbork-tasks %s*" (file-name-nondirectory path)))))
    (with-current-buffer buffer
      (when (file-exists-p path)
        (let ((coding-system-for-read 'utf-8))
          (insert-file-contents path)))
      (let ((org-inhibit-startup t))
        (delay-mode-hooks (org-mode)))
      (setq mbork-tasks--path path)
      (set-buffer-modified-p nil))
    buffer))

(defun mbork-tasks--write-buffer ()
  "Write the current task buffer back to its file."
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region nil nil mbork-tasks--path nil 'silent))
  (set-buffer-modified-p nil))

(defmacro mbork-tasks--with-files (&rest body)
  "Run BODY with the task files of `default-directory' read into buffers."
  (declare (indent 0) (debug t))
  `(let* ((mbork-tasks--dir (mbork-tasks--directory))
          (mbork-tasks--buffers nil))
     (unwind-protect
         (progn
           (dolist (name mbork-tasks-file-names)
             (push (cons name (mbork-tasks--read-file
                               (expand-file-name name mbork-tasks--dir)))
                   mbork-tasks--buffers))
           (setq mbork-tasks--buffers (nreverse mbork-tasks--buffers))
           ,@body)
       (dolist (entry mbork-tasks--buffers)
         (kill-buffer (cdr entry))))))

(defun mbork-tasks--buffer (name)
  "The buffer of the task file NAME."
  (cdr (assoc name mbork-tasks--buffers)))

(defun mbork-tasks--save ()
  "Write back every modified task buffer; return the files written."
  (let (written)
    (dolist (entry mbork-tasks--buffers)
      (with-current-buffer (cdr entry)
        (when (buffer-modified-p)
          (mbork-tasks--write-buffer)
          (push mbork-tasks--path written))))
    (nreverse written)))

;;;; Parsing tasks

;; A task is a plist: :file (its file name), :buffer, :pos (of the
;; headline), :line, :state, :priority (a character or nil), :id, :title
;; and :tags (the tag string or nil).

(defconst mbork-tasks-heading-re "\\`\\(T[0-9]+\\)\\(?:[ \t]+\\(.*\\)\\)?\\'"
  "A task's headline text: the ID, then the title.")

(defun mbork-tasks--section-bounds (title)
  "The bounds (BEG . END) of the top-level section TITLE, or nil.
BEG is the start of its headline, END the start of the next top-level one."
  (org-with-wide-buffer
   (goto-char (point-min))
   (when (re-search-forward (format "^\\* %s[ \t]*\\(:.*:\\)?[ \t]*$"
                                    (regexp-quote title))
                            nil t)
     (let ((beg (line-beginning-position)))
       (cons beg (save-excursion (org-end-of-subtree t t) (point)))))))

(defun mbork-tasks--task-at-point (file)
  "The task whose headline is at point, in the buffer of FILE."
  (let* ((components (org-heading-components))
         (heading (or (nth 4 components) ""))
         (matched (string-match mbork-tasks-heading-re heading)))
    (list :file file
          :buffer (current-buffer)
          :pos (line-beginning-position)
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
    (cond ((string-match-p "\\`T[0-9]+\\'" id) id)
          ((string-match-p "\\`[0-9]+\\'" id) (concat "T" id))
          (t (mbork-tasks--fail 1 "not a task ID: %s" id)))))

(defun mbork-tasks--find (id)
  "The task with ID; stop when there is none, or several."
  (let* ((id (mbork-tasks--normalize-id id))
         (found (seq-filter (lambda (task) (equal (plist-get task :id) id))
                            (mbork-tasks--all-tasks))))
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

(defun mbork-tasks--body-bounds ()
  "The bounds (BEG . END) of the description of the task at point.
It starts after the planning line and the drawers, and ends where the
task's subtree does."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (org-end-of-subtree t t) (point))))
      (org-end-of-meta-data t)
      (cons (min (point) end) end))))

(defun mbork-tasks--body (task)
  "The description of TASK."
  (mbork-tasks--at task
    (let ((bounds (mbork-tasks--body-bounds)))
      (buffer-substring-no-properties (car bounds) (cdr bounds)))))

;;;; Config

(defun mbork-tasks--keyword-property (name)
  "The value of the #+PROPERTY NAME in TODO.org, or nil."
  (with-current-buffer (mbork-tasks--buffer "TODO.org")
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
    (let (findings titles)
      (org-with-wide-buffer
       (goto-char (point-min))
       (while (re-search-forward "^\\* \\(.*?\\)[ \t]*\\(:[[:alnum:]_@#%:]+:\\)?[ \t]*$" nil t)
         (push (cons (match-string-no-properties 1) (line-number-at-pos)) titles)))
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
      (let ((version (cdr (assoc "TASKS_FORMAT" org-keyword-properties))))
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

(defun mbork-tasks--lint-nesting (file)
  "Findings about headlines nested inside tasks in FILE."
  (with-current-buffer (mbork-tasks--buffer file)
    (let ((bounds (mbork-tasks--section-bounds "Tasks"))
          findings)
      (when bounds
        (org-with-wide-buffer
         (goto-char (car bounds))
         (while (re-search-forward "^\\*\\*\\*+ " (cdr bounds) t)
           (push (mbork-tasks--finding file (line-number-at-pos) 'error
                                       "a headline inside a task; tasks are flat")
                 findings))))
      (nreverse findings))))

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
      (dolist (blocker (split-string (or (mbork-tasks--prop task "BLOCKED_BY") "")))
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
                             (mbork-tasks--lint-nesting file))))
    (unless team
      (push (mbork-tasks--finding "TODO.org" 1 'error "ASSIGNEE_ALL lists nobody") findings))
    (dolist (task tasks)
      (setq findings (append findings (mbork-tasks--lint-task task team ids))))
    (setq findings (append findings (mbork-tasks--lint-ids tasks) (mbork-tasks--lint-wip)))
    (seq-sort-by (lambda (finding)
                   (+ (* 1000000 (seq-position mbork-tasks-file-names (nth 0 finding)))
                      (nth 1 finding)))
                 #'< findings)))

(defun mbork-tasks--format-finding (finding)
  "FINDING as FILE:LINE: SEVERITY: MESSAGE, FILE relative to the current directory."
  (pcase-let ((`(,file ,line ,severity ,message) finding))
    (format "%s:%d: %s: %s"
            (file-relative-name (expand-file-name file mbork-tasks--dir))
            line severity message)))

(defun mbork-tasks--errors (findings)
  "The errors among FINDINGS."
  (seq-filter (lambda (finding) (eq (nth 2 finding) 'error)) findings))

;;;; Commands

(defun mbork-tasks-cmd-init (args)
  "Create the three task files: in the directory in ARGS, or else in the
repository's private directory, tasks/ -- $USER.local/ when there is
none yet."
  (let* ((dir (file-name-as-directory
               (if args
                   (expand-file-name (car args))
                 (let ((root (or (mbork-tasks--repo-root default-directory)
                                 (mbork-tasks--fail 1 "not in a Git repository; %s"
                                                    "say where: mbork-tasks init DIR"))))
                   (expand-file-name
                    "tasks"
                    (or (mbork-tasks--private-dir default-directory)
                        (expand-file-name (concat (user-login-name) ".local") root)))))))
         (existing (seq-filter (lambda (name) (file-exists-p (expand-file-name name dir)))
                               mbork-tasks-file-names)))
    (when existing
      (mbork-tasks--fail 1 "%s already holds %s" (abbreviate-file-name dir)
                         (string-join existing ", ")))
    (make-directory dir t)
    (let ((template (with-temp-buffer
                      (insert-file-contents mbork-tasks-template)
                      (buffer-string))))
      (dolist (name mbork-tasks-file-names)
        (with-temp-buffer
          (insert (replace-regexp-in-string
                   "{{USER}}" (user-login-name)
                   (replace-regexp-in-string "{{ROLE}}" (cdr (assoc name mbork-tasks-file-roles))
                                             template t t)
                   t t))
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region nil nil (expand-file-name name dir) nil 'silent)))))
    (mbork-tasks--out "Created %s in %s" (string-join mbork-tasks-file-names ", ")
                      (abbreviate-file-name dir))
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

;;;; The CLI

(defconst mbork-tasks-commands
  '(("init" mbork-tasks-cmd-init "[DIR]" "create the three task files")
    ("lint" mbork-tasks-cmd-lint "" "check the task files; exit 1 on errors"))
  "The commands: (NAME FUNCTION ARGUMENTS SUMMARY).")

(defun mbork-tasks--usage ()
  "Print the list of commands."
  (mbork-tasks--out "Usage: mbork-tasks COMMAND [ARGUMENTS]\n")
  (dolist (command mbork-tasks-commands)
    (mbork-tasks--out "  %-34s %s" (string-trim (concat (nth 0 command) " " (nth 2 command)))
                      (nth 3 command))))

(defun mbork-tasks-run (args)
  "Run the command in ARGS (a list of strings); return the exit code."
  (let ((command (assoc (car args) mbork-tasks-commands)))
    (condition-case err
        (cond ((member (car args) '(nil "help" "-h" "--help"))
               (mbork-tasks--usage)
               0)
              ((null command)
               (mbork-tasks--fail 1 "no command %s; see `mbork-tasks help'" (car args)))
              (t (or (funcall (nth 1 command) (cdr args)) 0)))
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

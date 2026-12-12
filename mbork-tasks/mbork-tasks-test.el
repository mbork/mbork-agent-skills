;;; mbork-tasks-test.el --- Tests of mbork-tasks  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run with:
;;
;;   emacs -Q --batch -l mbork-tasks/mbork-tasks-test.el -f ert-run-tests-batch-and-exit
;;
;; Every test works in a fresh temporary directory holding the task files,
;; and runs commands through `mbork-tasks-run', as the CLI does.

;;; Code:

(require 'ert)
(load (expand-file-name "mbork-tasks.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

;;;; Fixtures

(defvar mbork-tasks-test--stderr nil
  "What the command under test printed on stderr.")

(defun mbork-tasks-test--run (&rest args)
  "Run the command ARGS; return (EXIT-CODE STDOUT), stderr in a variable."
  (setq mbork-tasks-test--stderr "")
  (let (code)
    (cl-letf (((symbol-function 'mbork-tasks--err)
               (lambda (format-string &rest err-args)
                 (setq mbork-tasks-test--stderr
                       (concat mbork-tasks-test--stderr
                               (apply #'format format-string err-args) "\n")))))
      (let ((out (with-output-to-string (setq code (mbork-tasks-run args)))))
        (list code out)))))

(defun mbork-tasks-test--ok (&rest args)
  "Run the command ARGS, expect success, and return its stdout."
  (let ((result (apply #'mbork-tasks-test--run args)))
    (unless (equal (car result) 0)
      (ert-fail (list args (car result) (cadr result) mbork-tasks-test--stderr)))
    (cadr result)))

(defconst mbork-tasks-test--git-env
  '("GIT_AUTHOR_NAME=t" "GIT_AUTHOR_EMAIL=t@t" "GIT_COMMITTER_NAME=t" "GIT_COMMITTER_EMAIL=t@t"
    "GIT_CONFIG_GLOBAL=/dev/null")
  "A Git identity for the tests, and no global configuration.")

(defmacro mbork-tasks-test--in-temp-dir (dir prefix &rest body)
  "Run BODY in a fresh directory, its name in DIR, starting with PREFIX.
BODY runs as user tester, with MBORK_TASKS_USER unset, at a fixed time,
with a Git identity and no global Git configuration; the directory is
deleted afterwards."
  (declare (indent 2) (debug t))
  `(let* ((,dir (file-name-as-directory (make-temp-file ,prefix t)))
          (default-directory ,dir)
          (process-environment (append mbork-tasks-test--git-env '("MBORK_TASKS_USER")
                                       process-environment)))
     (unwind-protect
         (cl-letf (((symbol-function 'user-login-name) (lambda (&rest _) "tester"))
                   ((symbol-function 'mbork-tasks--now)
                    (lambda () (encode-time '(0 30 10 11 12 2026 nil -1 nil)))))
           ,@body)
       (delete-directory ,dir t))))

(defmacro mbork-tasks-test--in-dir (&rest body)
  "Run BODY in a fresh task directory, `dir', as `--in-temp-dir' says."
  (declare (indent 0) (debug t))
  `(mbork-tasks-test--in-temp-dir dir "mbork-tasks-test"
     (mbork-tasks-test--ok "init" dir)
     ,@body))

(defmacro mbork-tasks-test--in-repo (&rest body)
  "Run BODY in a fresh directory, `root', as `--in-temp-dir' says.
BODY makes the repository: a real one, or just a .git directory."
  (declare (indent 0) (debug t))
  `(mbork-tasks-test--in-temp-dir root "mbork-tasks-repo"
     ,@body))

(defun mbork-tasks-test--file (name)
  "The contents of the task file NAME."
  (mbork-tasks--file-string (expand-file-name name default-directory)))

(defun mbork-tasks-test--edit-file (name regexp replacement)
  "Replace every match of REGEXP in the file NAME by REPLACEMENT, literally.
An empty match, such as \"\\\\'\" for the end, is replaced once.  No
match at all is an error: the test would check nothing."
  (let ((path (expand-file-name name default-directory))
        (done-flag nil)
        (replaced-flag nil))
    (with-temp-file path
      (insert-file-contents path)
      (while (and (not done-flag) (re-search-forward regexp nil t))
        (setq done-flag (= (match-beginning 0) (match-end 0)))
        (replace-match replacement t t)
        (setq replaced-flag t)))
    (unless replaced-flag
      (error "No match for %S in %s" regexp name))))

(defun mbork-tasks-test--insert-tasks (name text)
  "Insert TEXT right after the * Tasks headline of the task file NAME."
  (mbork-tasks-test--edit-file name "^\\* Tasks\n" (concat "* Tasks\n" text)))

;;;; Init and the task directory

(ert-deftest mbork-tasks-test-init-creates-clean-files ()
  (mbork-tasks-test--in-dir
    (should (string-match-p "ASSIGNEE_ALL tester" (mbork-tasks-test--file "TODO.org")))
    (should (string-match-p "=BACKLOG.org=, holds" (mbork-tasks-test--file "BACKLOG.org")))
    ;; Outside a repository, the project is named after the task directory.
    (should (string-prefix-p (format "#+TITLE: Backlog for project %s\n"
                                     (file-name-nondirectory (directory-file-name dir)))
                             (mbork-tasks-test--file "BACKLOG.org")))
    (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))))

(ert-deftest mbork-tasks-test-init-project ()
  (mbork-tasks-test--in-repo
    (make-directory (expand-file-name ".git" root))
    (mbork-tasks-test--ok "init" "tasks")
    (should (string-prefix-p
             (format "#+TITLE: Tasks at hand for project %s\n"
                     (file-name-nondirectory (directory-file-name root)))
             (mbork-tasks-test--file "tasks/TODO.org")))
    (mbork-tasks-test--ok "init" "--project" "acme" "other")
    (should (string-prefix-p "#+TITLE: Closed tasks for project acme\n"
                             (mbork-tasks-test--file "other/CLOSED.org")))
    (should (equal (car (mbork-tasks-test--run "init" "--project" " " "third")) 1))
    (should (equal (car (mbork-tasks-test--run "init" "a" "b")) 1))
    (should-not (file-exists-p (expand-file-name "third" root)))))

(ert-deftest mbork-tasks-test-init-refuses-existing-files ()
  (mbork-tasks-test--in-dir
    (should (equal (car (mbork-tasks-test--run "init" dir)) 1))
    ;; Nor does a project name taken from a directory span two lines.
    (should (equal (car (mbork-tasks-test--run "init" "bad\nname")) 1))
    (should-not (file-exists-p (expand-file-name "bad\nname" dir)))))

(ert-deftest mbork-tasks-test-private-directory ()
  (mbork-tasks-test--in-repo
    (cl-letf (((symbol-function 'user-login-name) (lambda (&rest _) "janek")))
      (make-directory (expand-file-name ".git" root))
      (should (equal (car (mbork-tasks-test--run "lint")) 1))
      (mbork-tasks-test--ok "init")
      (should (file-exists-p (expand-file-name "janek.local/tasks/TODO.org" root)))
      (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))
      (make-directory (expand-file-name "other.local" root))
      (should (equal (car (mbork-tasks-test--run "lint")) 1))
      (should (string-match-p "several private" mbork-tasks-test--stderr)))))

(ert-deftest mbork-tasks-test-locked-file ()
  (mbork-tasks-test--in-dir
    (make-symbolic-link "tester@host.1234" (expand-file-name ".#TODO.org" dir))
    (should (equal (car (mbork-tasks-test--run "lint")) 2))))

(ert-deftest mbork-tasks-test-lock ()
  (mbork-tasks-test--in-dir
    (let ((lock (expand-file-name mbork-tasks-lock-name dir))
          (mbork-tasks-lock-tries 2))
      ;; Released after a command, also after a failing one.
      (mbork-tasks-test--ok "add" "One")
      (should-not (file-symlink-p lock))
      (should (equal (car (mbork-tasks-test--run "show" "T9")) 1))
      (should-not (file-symlink-p lock))
      ;; Held by a live process (this one): refused.
      (make-symbolic-link (format "other@%s.%d" (system-name) (emacs-pid)) lock)
      (should (equal (car (mbork-tasks-test--run "add" "Two")) 2))
      (should (string-match-p "locked by other@" mbork-tasks-test--stderr))
      (should-not (string-match-p "T2" (mbork-tasks-test--file "BACKLOG.org")))
      ;; Left by a process that is gone: taken over.
      (delete-file lock)
      (make-symbolic-link (format "other@%s.%d" (system-name) 999999999) lock)
      (mbork-tasks-test--ok "add" "Two")
      (should-not (file-symlink-p lock))
      ;; A stale lock replaced by a fresh one before this command
      ;; renamed it: the fresh one is put back.
      (let ((fresh (format "other@%s.%d" (system-name) (emacs-pid)))
            (stale (format "other@%s.%d" (system-name) 999999999)))
        (make-symbolic-link fresh lock)
        (mbork-tasks--break-stale-lock lock stale)
        (should (equal (file-symlink-p lock) fresh))
        (delete-file lock)
        (make-symbolic-link stale lock)
        (mbork-tasks--break-stale-lock lock stale)
        (should-not (file-symlink-p lock))
        ;; Gone already, renamed by another command: nothing to do.
        (mbork-tasks--break-stale-lock lock stale)
        ;; A plain file or a directory in its place is no lock, but
        ;; someone's: back in place, untouched.
        (with-temp-file lock (insert "junk\n"))
        (mbork-tasks--break-stale-lock lock stale)
        (should (equal (mbork-tasks--file-string lock) "junk\n"))
        (delete-file lock)
        (make-directory lock)
        (mbork-tasks--break-stale-lock lock stale)
        (should (file-directory-p lock))
        (should (equal (car (mbork-tasks-test--run "add" "Three")) 2))
        (delete-directory lock)
        ;; A lock taken while the file is away: the lock stays, and the
        ;; file stays at the fresh name.
        (let ((away (concat lock ".away"))
              (rename (symbol-function 'rename-file))
              (first-flag t))
          (with-temp-file lock (insert "junk\n"))
          (cl-letf (((symbol-function 'make-temp-name) (lambda (_prefix) away))
                    ((symbol-function 'rename-file)
                     (lambda (from to &optional ok-if-already-exists)
                       (funcall rename from to ok-if-already-exists)
                       (when first-flag
                         (setq first-flag nil)
                         (make-symbolic-link fresh lock)))))
            (mbork-tasks--break-stale-lock lock stale))
          (should (equal (file-symlink-p lock) fresh))
          (should (equal (mbork-tasks--file-string away) "junk\n"))
          (delete-file away)
          (delete-file lock))
        ;; A file already at the fresh name the rename picks is not
        ;; overwritten: the rename refuses, and the stale lock stays.
        (let ((kept (concat lock ".kept")))
          (with-temp-file kept (insert "kept\n"))
          (make-symbolic-link stale lock)
          (cl-letf (((symbol-function 'make-temp-name) (lambda (_prefix) kept)))
            (mbork-tasks--break-stale-lock lock stale))
          (should (equal (file-symlink-p lock) stale))
          (should (equal (mbork-tasks--file-string kept) "kept\n"))
          (delete-file kept)
          (delete-file lock))
        (should-not (directory-files dir nil "\\.lock\\."))))))

;;;; Lint

(ert-deftest mbork-tasks-test-lint-finds-errors ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--insert-tasks
     "BACKLOG.org"
     (concat "** STARTED T1 Started in the backlog\n"
             ":PROPERTIES:\n:CREATED: [2026-12-11 Fri 10:00]\n:CREATED_BY: janek\n"
             ":BLOCKED_BY: T9\n:END:\nDone when: never.\n"
             "*** nested\n"
             "** TODO T1 Same ID\n"
             "#+PROPERTY: ASSIGNEE_ALL+ janek\n"
             "** TODO no ID\n"))
    (let* ((result (mbork-tasks-test--run "lint"))
           (out (cadr result)))
      (should (equal (car result) 1))
      (dolist (expected '("STARTED in BACKLOG.org" "CREATED_BY janek is not in ASSIGNEE_ALL"
                          "BLOCKED_BY names T9" "tasks are flat" "T1 is also at"
                          "no task ID" "no CREATED property"
                          "#+PROPERTY: inside * Tasks"))
        (should (string-match-p (regexp-quote expected) out))))))

(ert-deftest mbork-tasks-test-lint-config-must-match ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--edit-file "CLOSED.org" "WIP_K 3" "WIP_K 4")
    (should (string-match-p "Config differs" (cadr (mbork-tasks-test--run "lint"))))))

(ert-deftest mbork-tasks-test-foreign-keywords ()
  (mbork-tasks-test--in-dir
    ;; Refused before Org reads the file, by every command, read-only
    ;; ones too; the template's own keywords pass.
    (mbork-tasks-test--edit-file "BACKLOG.org" "\\'"
                                 "#+setupfile: elsewhere.org\n#+INCLUDE: other.org\n")
    (dolist (command '("lint" "status"))
      (should (equal (car (mbork-tasks-test--run command)) 1))
      ;; Every line not allowed, in one go.
      (dolist (keyword '("SETUPFILE" "INCLUDE"))
        (should (string-match-p
                 (format "BACKLOG.org:[0-9]+: error: #\\+%s: is not one of a task file's keywords"
                         keyword)
                 mbork-tasks-test--stderr)))))
  ;; In a task's body too, even a harmless keyword.
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "One")
    (mbork-tasks-test--edit-file "BACKLOG.org" "^\\* Config" "#+NAME: a-block\n* Config")
    (should (equal (car (mbork-tasks-test--run "status")) 1))
    (should (string-match-p "BACKLOG.org:[0-9]+: error: #\\+NAME: is not one"
                            mbork-tasks-test--stderr))))

(ert-deftest mbork-tasks-test-lint-keyword-on-section ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--edit-file "TODO.org" "^\\* Tasks$" "* DONE Tasks")
    (let ((result (mbork-tasks-test--run "lint")))
      (should (equal (car result) 1))
      (should (string-match-p "keyword or priority on top-level headline \"Tasks\""
                              (cadr result))))))

(ert-deftest mbork-tasks-test-lint-wip-limit ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--insert-tasks
     "TODO.org"
     (mapconcat (lambda (n)
                  (format (concat "** TODO T%d Task\n:PROPERTIES:\n"
                                  ":CREATED: [2026-12-11 Fri 10:00]\n:CREATED_BY: tester\n"
                                  ":END:\nDone when: done.\n")
                          n))
                (number-sequence 1 7) ""))
    (let ((result (mbork-tasks-test--run "lint")))
      (should (equal (car result) 0))
      (should (string-match-p "7 tasks, over the limit of 6" (cadr result))))))

;;;; Adding and editing tasks

(defun mbork-tasks-test--write-text (text)
  "Write TEXT to a fresh file in the current directory; return its name."
  (let ((file (make-temp-file (expand-file-name "text" default-directory))))
    (with-temp-file file
      (insert text))
    file))

(ert-deftest mbork-tasks-test-add ()
  (mbork-tasks-test--in-dir
    (let ((body (mbork-tasks-test--write-text "Why and what.\n\nDone when: it works.\n")))
      (should (equal (mbork-tasks-test--ok "add" "--priority" "a" "--tags" "ui:db"
                                           "--effort" "0:30" "--body" body
                                           "Fix" "the" "login")
                     "Added T1 to BACKLOG.org\n"))
      (should (equal (mbork-tasks-test--ok "add" "--todo" "Second") "Added T2 to TODO.org\n"))
      (let ((backlog (mbork-tasks-test--file "BACKLOG.org")))
        (should (string-match-p "^\\*\\* TODO \\[#A\\] T1 Fix the login +:ui:db:$" backlog))
        (should (string-match-p "^:CREATED: +\\[2026-12-11 Fri 10:30\\]$" backlog))
        (should (string-match-p "^:CREATED_BY: tester$" backlog))
        (should (string-match-p "^:Effort: +0:30$" backlog))
        (should (string-match-p ":END:\nWhy and what.\n\nDone when: it works.\n\\* Config"
                                backlog)))
      (should (string-match-p "^\\*\\* TODO T2 Second$" (mbork-tasks-test--file "TODO.org")))
      ;; T2 has no "Done when:", a warning only.
      (should (equal (car (mbork-tasks-test--run "lint")) 0)))))

(ert-deftest mbork-tasks-test-add-refuses-bad-input ()
  (mbork-tasks-test--in-dir
    (should (equal (car (mbork-tasks-test--run "add")) 1))
    (should (equal (car (mbork-tasks-test--run "add" "--priority" "D" "Title")) 1))
    (should (equal (car (mbork-tasks-test--run "add" "--assignee" "nobody" "Title")) 1))
    (should (equal (car (mbork-tasks-test--run "add" "--blocked-by" "T7" "Title")) 1))
    (should (equal (car (mbork-tasks-test--run "add" "--frobnicate" "Title")) 1))
    (dolist (text '("Text\n* A headline\n" "Text\n:END:\n" "Text\n#+PROPERTY: ASSIGNEE_ALL+ x\n"
                    "Text\n  #+todo: A | B\n"))
      (let ((body (mbork-tasks-test--write-text text)))
        (should (equal (car (mbork-tasks-test--run "add" "--body" body "Title")) 1))))
    ;; A block is fine: its #+ lines have no colon.
    (let ((body (mbork-tasks-test--write-text "#+begin_src sh\nls\n#+end_src\nDone when: ok.\n")))
      (mbork-tasks-test--ok "add" "--body" body "Title")
      (mbork-tasks-test--ok "set" "T1" "title" "Other")
      (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))
      ;; A state note gets the same checks as a description.
      (dolist (note '("why\n:END:" "#+TODO: X | Y" "why\n* Headline"))
        (should (equal (car (mbork-tasks-test--run "state" "T1" "canceled" note)) 1)))
      (should (string-match-p "^\\*\\* TODO T1 Other$" (mbork-tasks-test--file "BACKLOG.org"))))
    (should (equal (car (mbork-tasks-test--run "add" "Two\nlines")) 1))
    (should-not (string-match-p "T2" (mbork-tasks-test--file "BACKLOG.org")))))

(ert-deftest mbork-tasks-test-add-refuses-on-lint-errors ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--insert-tasks "BACKLOG.org" "** TODO no ID\n")
    (should (equal (car (mbork-tasks-test--run "add" "Title")) 1))
    (should (string-match-p "lint errors" mbork-tasks-test--stderr))))

(ert-deftest mbork-tasks-test-show-and-body ()
  (mbork-tasks-test--in-dir
    (let ((body (mbork-tasks-test--write-text "Text.\nDone when: done.\n")))
      (mbork-tasks-test--ok "add" "--body" body "A task")
      (let ((out (mbork-tasks-test--ok "show" "t1")))
        (should (string-prefix-p "T1 in BACKLOG.org:" out))
        (should (string-match-p "^\\*\\* TODO T1 A task$" out)))
      (should (equal (mbork-tasks-test--ok "body" "1") "Text.\nDone when: done.\n"))
      (should (equal (car (mbork-tasks-test--run "show" "T9")) 1)))))

(ert-deftest mbork-tasks-test-set-body ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "One")
    (mbork-tasks-test--ok "add" "Two")
    (let ((body (mbork-tasks-test--write-text "New text.\nDone when: now.\n")))
      (mbork-tasks-test--ok "set-body" "T1" body)
      (should (equal (mbork-tasks-test--ok "body" "T1") "New text.\nDone when: now.\n"))
      (should (equal (mbork-tasks-test--ok "body" "T2") ""))
      ;; The last task of a file, whose body runs up to * Config.
      (mbork-tasks-test--ok "set-body" "T2" body)
      (should (equal (mbork-tasks-test--ok "body" "T2") "New text.\nDone when: now.\n"))
      (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n")))))

(ert-deftest mbork-tasks-test-set ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "Old title")
    (mbork-tasks-test--ok "add" "Other")
    (mbork-tasks-test--ok "set" "T1" "title" "New" "title")
    (mbork-tasks-test--ok "set" "T1" "priority" "c")
    (mbork-tasks-test--ok "set" "T1" "tags" "ui")
    (mbork-tasks-test--ok "set" "T1" "assignee" "tester")
    (mbork-tasks-test--ok "set" "T1" "sloc" "40")
    (mbork-tasks-test--ok "set" "T1" "blocked_by" "t2")
    (mbork-tasks-test--ok "set" "T1" "deadline" "2026-12-20")
    (mbork-tasks-test--ok "set" "T2" "scheduled" "2026-12-14")
    (let ((backlog (mbork-tasks-test--file "BACKLOG.org")))
      (should (string-match-p "^\\*\\* TODO \\[#C\\] T1 New title +:ui:$" backlog))
      (should (string-match-p "^DEADLINE: <2026-12-20 Sun>$" backlog))
      (should (string-match-p "^SCHEDULED: <2026-12-14 Mon>$" backlog))
      (should (string-match-p "^:ASSIGNEE: +tester$" backlog))
      (should (string-match-p "^:SLOC: +40$" backlog))
      (should (string-match-p "^:BLOCKED_BY: +T2$" backlog)))
    (mbork-tasks-test--ok "set" "T1" "priority")
    (mbork-tasks-test--ok "set" "T1" "tags")
    (mbork-tasks-test--ok "set" "T1" "assignee")
    (mbork-tasks-test--ok "set" "T1" "deadline")
    (let ((backlog (mbork-tasks-test--file "BACKLOG.org")))
      (should (string-match-p "^\\*\\* TODO T1 New title$" backlog))
      (should-not (string-match-p "^DEADLINE\\|^:ASSIGNEE:" backlog)))
    (dolist (bad '(("T1" "created" "x") ("T1" "assignee" "nobody") ("T1" "effort" "1h")
                   ("T1" "title") ("T1" "blocked_by" "T9") ("T1" "ITEM" "x")
                   ("T1" "title" "a\n** TODO T9 Injected") ("T1" "custom" "a\n:END:")
                   ("T1" "bad name" "x") ("T1" "a:b" "x")
                   ("T1" "title" "Ends in :db:") ("T1" "title" ":a:b:")
                   ("T1" "title" "Ends in :a::b:")
                   ("T1" "deadline" "2026-12-20junk") ("T1" "deadline" "2026-02-30")
                   ("T1" "scheduled" "tomorrow")))
      (should (equal (car (apply #'mbork-tasks-test--run "set" bad)) 1)))
    ;; The refused 2026-02-30 was not rolled over into March either.
    (should-not (string-match-p "DEADLINE: <2026-03"
                                (mbork-tasks-test--file "BACKLOG.org")))
    (should (equal (car (mbork-tasks-test--run "add" "Ends in :db:")) 1))
    ;; A colon inside the title is no tag.
    (mbork-tasks-test--ok "set" "T1" "title" "Fix the :db: layer")
    (should (string-match-p "^\\*\\* TODO T1 Fix the :db: layer$"
                            (mbork-tasks-test--file "BACKLOG.org")))
    (should-not (string-match-p "error" (mbork-tasks-test--ok "lint")))))

;;;; States and moves

(ert-deftest mbork-tasks-test-waiting-leaves-the-backlog ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (should (equal (mbork-tasks-test--ok "state" "T1" "waiting" "on Bob")
                   "T1: TODO -> WAITING (moved to TODO.org)\n"))
    (should (string-match-p "^\\*\\* WAITING T1 " (mbork-tasks-test--file "TODO.org")))
    (should-not (string-match-p "error" (mbork-tasks-test--ok "lint")))
    (mbork-tasks-test--ok "state" "T1" "todo")
    (should-not (string-match-p "error" (mbork-tasks-test--ok "lint")))))

(ert-deftest mbork-tasks-test-state-flow ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (should (equal (mbork-tasks-test--ok "state" "T1")
                   "T1 TODO -> STARTED, WAITING (note), CANCELED (note)\n"))
    (should (equal (mbork-tasks-test--ok "state" "T1" "started")
                   "T1: TODO -> STARTED (assigned to tester; moved to TODO.org)\n"))
    (mbork-tasks-test--ok "state" "T1" "in-review")
    (should (equal (car (mbork-tasks-test--run "state" "T1" "started")) 1))
    (should (string-match-p "needs a note" mbork-tasks-test--stderr))
    (mbork-tasks-test--ok "state" "T1" "started" "Rename" "the" "function")
    (mbork-tasks-test--ok "state" "T1" "waiting" "The API key")
    (mbork-tasks-test--ok "state" "T1" "in-review")
    (should (equal (mbork-tasks-test--ok "state" "T1" "done")
                   "T1: IN-REVIEW -> DONE (moved to CLOSED.org)\n"))
    (should-not (string-match-p "T1" (mbork-tasks-test--file "TODO.org")))
    (let ((closed (mbork-tasks-test--file "CLOSED.org"))
          (stamp "\\[2026-12-11 Fri 10:30\\]"))
      (should (string-match-p (concat "^\\*\\* DONE T1 A task\nCLOSED: " stamp) closed))
      (should (string-match-p
               (concat ":LOGBOOK:\n"
                       "- State \"DONE\"       from \"IN-REVIEW\"  " stamp "\n"
                       "- State \"IN-REVIEW\"  from \"WAITING\"    " stamp "\n"
                       "- State \"WAITING\"    from \"STARTED\"    " stamp " \\\\\\\\\n"
                       "  The API key\n"
                       "- State \"STARTED\"    from \"IN-REVIEW\"  " stamp " \\\\\\\\\n"
                       "  Rename the function\n"
                       "- State \"IN-REVIEW\"  from \"STARTED\"    " stamp "\n"
                       "- State \"STARTED\"    from \"TODO\"       " stamp "\n"
                       ":END:\n")
               closed)))
    (should (equal (car (mbork-tasks-test--run "state" "T1" "started")) 1))
    (should (equal (car (mbork-tasks-test--run "state" "T1" "bogus")) 1))
    (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))))

(ert-deftest mbork-tasks-test-cancel-needs-note ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (should (equal (car (mbork-tasks-test--run "state" "T1" "canceled")) 1))
    (mbork-tasks-test--ok "state" "T1" "canceled" "Not needed")
    (should (string-match-p "^\\*\\* CANCELED T1" (mbork-tasks-test--file "CLOSED.org")))))

(ert-deftest mbork-tasks-test-promote-demote ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (should (equal (mbork-tasks-test--ok "promote" "T1") "Promoted T1 to TODO.org\n"))
    (should (equal (car (mbork-tasks-test--run "promote" "T1")) 1))
    (mbork-tasks-test--ok "state" "T1" "started")
    (should (equal (mbork-tasks-test--ok "demote" "T1")
                   "Demoted T1 to BACKLOG.org (STARTED -> TODO)\n"))
    (let ((backlog (mbork-tasks-test--file "BACKLOG.org")))
      (should (string-match-p "^\\*\\* TODO T1 A task$" backlog))
      (should (string-match-p "^- State \"TODO\" .* \\\\\\\\\n  moved to the backlog$"
                              backlog)))
    (should (equal (car (mbork-tasks-test--run "demote" "T1")) 1))))

(defun mbork-tasks-test--git (&rest args)
  "Run git with ARGS, and fail the test unless it succeeds."
  (with-temp-buffer
    (unless (equal (apply #'call-process "git" nil t nil args) 0)
      (ert-fail (list (cons "git" args) (buffer-string))))))

(defun mbork-tasks-test--private-file (name)
  "The contents of the task file NAME in tester.local/tasks/."
  (mbork-tasks--file-string (expand-file-name name "tester.local/tasks")))

(ert-deftest mbork-tasks-test-review-measures-diff ()
  (mbork-tasks-test--in-repo
    (mbork-tasks-test--git "init" "--quiet" "--initial-branch=main")
    (with-temp-file "code.txt" (insert "one\ntwo\n"))
    (mbork-tasks-test--git "add" "code.txt")
    (mbork-tasks-test--git "commit" "--quiet" "-m" "start")
    (make-directory "tester.local")
    (with-temp-file ".git/info/exclude" (insert "tester.local\n"))
    (mbork-tasks-test--ok "init")
    (mbork-tasks-test--ok "add" "A task")
    (mbork-tasks-test--ok "add" "Another")
    (mbork-tasks-test--ok "add" "A third")
    (mbork-tasks-test--ok "state" "T2" "started")
    ;; Off the task's branch: said, not measured.
    (should (equal (mbork-tasks-test--ok "state" "T2" "in-review")
                   (concat "T2: STARTED -> IN-REVIEW "
                           "(SLOC_ACTUAL not measured: on branch main, not T2's)\n")))
    ;; Uncommitted changes and a new file not added yet count.
    (mbork-tasks-test--git "checkout" "--quiet" "-b" "t1_feature")
    (with-temp-file "code.txt" (insert "one\n2\nthree\n"))
    (with-temp-file "new.txt" (insert "a\nb\n"))
    ;; A symlink is one line, dangling or not: the live one, to the
    ;; three lines of code.txt, is not followed.
    (make-symbolic-link "code.txt" "live")
    (make-symbolic-link "nowhere" "dangling")
    (should (equal (mbork-tasks--untracked-size) 4))
    ;; An untracked repository, listed as nested/, adds nothing.
    (mbork-tasks-test--git "init" "--quiet" "nested")
    (should (equal (mbork-tasks--untracked-size) 4))
    (mbork-tasks-test--ok "state" "T1" "started")
    (should (equal (mbork-tasks-test--ok "state" "T1" "in-review")
                   "T1: STARTED -> IN-REVIEW (SLOC_ACTUAL 7)\n"))
    (delete-directory "nested" t)
    (delete-file "live")
    (delete-file "dangling")
    (let ((todo (mbork-tasks-test--private-file "TODO.org")))
      (should (string-match-p "^:SLOC_ACTUAL: +7$" todo))
      (should (string-match-p "^:SLOC_MEASURED: \\[2026-12-11 Fri 10:30\\] at IN-REVIEW$"
                              todo)))
    ;; Still on the unmerged branch at DONE: measured again.
    (with-temp-file "code.txt" (insert "one\n2\nthree\nfour\n"))
    (mbork-tasks-test--git "add" "code.txt" "new.txt")
    (mbork-tasks-test--git "commit" "--quiet" "-m" "T1")
    (should (equal (mbork-tasks-test--ok "state" "T1" "done")
                   "T1: IN-REVIEW -> DONE (SLOC_ACTUAL 6; moved to CLOSED.org)\n"))
    (should (string-match-p "^:SLOC_MEASURED: \\[2026-12-11 Fri 10:30\\] at DONE$"
                            (mbork-tasks-test--private-file "CLOSED.org")))
    ;; On a branch merged into main already: the old value stands, even
    ;; with something left uncommitted.
    (mbork-tasks-test--git "checkout" "--quiet" "-b" "t3")
    (with-temp-file "code.txt" (insert "five\n"))
    (mbork-tasks-test--git "commit" "--quiet" "-a" "-m" "T3")
    (mbork-tasks-test--ok "state" "T3" "started")
    (mbork-tasks-test--ok "state" "T3" "in-review")
    (mbork-tasks-test--git "checkout" "--quiet" "main")
    (mbork-tasks-test--git "merge" "--quiet" "--ff-only" "t3")
    (mbork-tasks-test--git "checkout" "--quiet" "t3")
    (with-temp-file "scratch.txt" (insert "a\nb\nc\n"))
    (should (equal (mbork-tasks-test--ok "state" "T3" "done")
                   "T3: IN-REVIEW -> DONE (moved to CLOSED.org)\n"))
    (delete-file "scratch.txt")
    (let ((closed (mbork-tasks-test--private-file "CLOSED.org")))
      (should (string-match-p "^:SLOC_ACTUAL: +5$" closed))
      (should (string-match-p "^:SLOC_MEASURED: .* at IN-REVIEW$" closed)))
    ;; Off the branch at DONE: the old value stands, nothing said.
    (mbork-tasks-test--git "checkout" "--quiet" "main")
    (should (equal (mbork-tasks-test--ok "state" "T2" "done")
                   "T2: IN-REVIEW -> DONE (moved to CLOSED.org)\n"))
    ;; Taken to IN-REVIEW off its branch, then closed on it after a
    ;; merge, with a stray file around: still not measured.
    (mbork-tasks-test--ok "add" "A fourth")
    (mbork-tasks-test--ok "state" "T4" "started")
    (mbork-tasks-test--ok "state" "T4" "in-review")
    (mbork-tasks-test--git "checkout" "--quiet" "-b" "t4")
    (with-temp-file "code.txt" (insert "six\n"))
    (mbork-tasks-test--git "commit" "--quiet" "-a" "-m" "T4")
    (mbork-tasks-test--git "checkout" "--quiet" "main")
    (mbork-tasks-test--git "merge" "--quiet" "--ff-only" "t4")
    (mbork-tasks-test--git "checkout" "--quiet" "t4")
    (with-temp-file "scratch.txt" (insert "a\n"))
    (should (equal (mbork-tasks-test--ok "state" "T4" "done")
                   "T4: IN-REVIEW -> DONE (moved to CLOSED.org)\n"))
    (delete-file "scratch.txt")
    (should-not (string-match-p "SLOC_ACTUAL" (mbork-tasks-test--ok "show" "T4")))))

(ert-deftest mbork-tasks-test-review-without-git ()
  (mbork-tasks-test--in-repo
    (make-directory ".git")
    (make-directory "tester.local/tasks" t)
    (mbork-tasks-test--ok "init" "tester.local/tasks")
    (mbork-tasks-test--ok "add" "A task")
    (mbork-tasks-test--ok "state" "T1" "started")
    (let ((exec-path nil))
      (should (string-match-p "SLOC_ACTUAL not measured"
                              (mbork-tasks-test--ok "state" "T1" "in-review"))))))

(ert-deftest mbork-tasks-test-task-branch-names ()
  (dolist (branch '("t42" "T42-fix" "t42_fix" "t42/fix"))
    (should (mbork-tasks--task-branch-p branch "T42")))
  (dolist (branch '("t420" "t4" "main" "fix-t42"))
    (should-not (mbork-tasks--task-branch-p branch "T42"))))

;;;; Status and next

(defun mbork-tasks-test--board ()
  "Build a board: tasks in every open state, a blocked one, a backlog."
  (dolist (title '("Review me" "Waiting" "Rework" "Backlog one" "Backlog two"))
    (mbork-tasks-test--ok "add" title))
  (mbork-tasks-test--ok "add" "--todo" "Plain")
  (mbork-tasks-test--ok "add" "--todo" "--priority" "A" "Urgent")
  (mbork-tasks-test--ok "add" "--todo" "--blocked-by" "T7" "Blocked")
  (mbork-tasks-test--ok "state" "T1" "started")
  (mbork-tasks-test--ok "state" "T1" "in-review")
  (mbork-tasks-test--ok "state" "T2" "started")
  (mbork-tasks-test--ok "state" "T2" "waiting" "Key from Bob")
  (mbork-tasks-test--ok "state" "T3" "started")
  (mbork-tasks-test--ok "state" "T3" "in-review")
  (mbork-tasks-test--ok "state" "T3" "started" "Fix naming"))

(ert-deftest mbork-tasks-test-status ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--board)
    (let ((out (mbork-tasks-test--ok "status")))
      (should (string-prefix-p "TODO.org: 6 of at most 6 tasks\n" out))
      (should (string-match-p (concat "T3 +STARTED.*\n.*T1 +IN-REVIEW.*\n"
                                      ".*T2 +WAITING .*Waiting  (waiting: Key from Bob)\n"
                                      ".*T6 +TODO.*\n.*T7 +TODO.*\n"
                                      ".*T8 +TODO .*Blocked  (blocked by T7)\n")
                              out))
      (should (string-match-p "BACKLOG.org: 2 tasks; CLOSED.org: 0 tasks" out)))))

(ert-deftest mbork-tasks-test-next ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--board)
    (should (equal (mapcar (lambda (line) (car (split-string line)))
                           (split-string (mbork-tasks-test--ok "next" "-n" "10") "\n" t))
                   '("T3" "T1" "T7" "T6" "T4" "T5")))
    (should (string-match-p "T3 .*(rework: Fix naming)" (mbork-tasks-test--ok "next" "-n" "1")))
    (should (= 3 (length (split-string (mbork-tasks-test--ok "next") "\n" t))))
    ;; A deadline comes before any priority.
    (mbork-tasks-test--ok "set" "T6" "deadline" "2027-01-10")
    (should (equal (mapcar (lambda (line) (car (split-string line)))
                           (split-string (mbork-tasks-test--ok "next" "-n" "10") "\n" t))
                   '("T3" "T1" "T6" "T7" "T4" "T5")))
    (should (equal (car (mbork-tasks-test--run "next" "-n" "0")) 1))))

(ert-deftest mbork-tasks-test-clock-lines-on-top ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--board)
    ;; Clocking a task in Emacs puts CLOCK lines on top of its LOGBOOK.
    (mbork-tasks-test--edit-file
     "TODO.org" "^:LOGBOOK:\n"
     ":LOGBOOK:\nCLOCK: [2026-12-11 Fri 09:00]--[2026-12-11 Fri 09:30] =>  0:30\n")
    (should (string-match-p "T3 .*(rework: Fix naming)" (mbork-tasks-test--ok "next" "-n" "1")))
    (should (string-match-p "T2 +WAITING .*(waiting: Key from Bob)"
                            (mbork-tasks-test--ok "status")))))

(ert-deftest mbork-tasks-test-closed-goes-nowhere ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (mbork-tasks-test--ok "state" "T1" "canceled" "Not needed")
    (should (equal (mbork-tasks-test--ok "state" "T1") "T1 CANCELED -> nothing\n"))
    (should (equal (car (mbork-tasks-test--run "state" "T1" "started")) 1))
    (should (string-match-p "it may go to nothing$" mbork-tasks-test--stderr))))

(ert-deftest mbork-tasks-test-next-in-a-team ()
  (mbork-tasks-test--in-dir
    (dolist (name mbork-tasks-file-names)
      (mbork-tasks-test--edit-file name "ASSIGNEE_ALL tester" "ASSIGNEE_ALL tester janek"))
    (let ((process-environment (cons "MBORK_TASKS_USER=janek" process-environment)))
      (mbork-tasks-test--ok "add" "--todo" "Janek's")
      (mbork-tasks-test--ok "state" "T1" "started")
      (mbork-tasks-test--ok "state" "T1" "in-review"))
    (should (equal (car (mbork-tasks-test--run "next")) 1))
    (should (string-match-p "MBORK_TASKS_USER" mbork-tasks-test--stderr))
    (let ((process-environment (cons "MBORK_TASKS_USER=tester" process-environment)))
      (should (string-match-p "T1 .*(to review)" (mbork-tasks-test--ok "next"))))
    (should (equal (mbork-tasks-test--ok "next" "janek") "Nothing ready for janek\n"))))

;;;; Notes

(ert-deftest mbork-tasks-test-wrap-keeps-history ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "Next: tests.\n"))
    (cl-letf (((symbol-function 'mbork-tasks--now)
               (lambda () (encode-time '(0 0 12 11 12 2026 nil -1 nil)))))
      (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "Next: ship.\n")))
    (should (equal (mbork-tasks-test--file "notes/T1.org")
                   (concat "#+TITLE: T1 A task\n"
                           "* Current\n:PROPERTIES:\n"
                           ":WRAPPED:  [2026-12-11 Fri 12:00]\n:WRAPPED_BY: tester\n"
                           ":END:\nNext: ship.\n"
                           "* History\n"
                           "** [2026-12-11 Fri 10:30] tester\nNext: tests.\n")))
    (let ((out (mbork-tasks-test--ok "resume" "T1")))
      (should (string-match-p
               "Current, wrapped \\[2026-12-11 Fri 12:00\\] by tester:\nNext: ship.\n\\'" out))
      (should-not (string-match-p "tests" out)))
    (should (equal (car (mbork-tasks-test--run "wrap" "T1"
                                               (mbork-tasks-test--write-text "* Heading\n")))
                   1))
    (should (equal (car (mbork-tasks-test--run "wrap" "T1" (mbork-tasks-test--write-text ""))) 1))
    (should-not (string-match-p "error" (mbork-tasks-test--ok "lint")))))

(ert-deftest mbork-tasks-test-wrap-keeps-hand-written-current ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "A task")
    (make-directory "notes")
    ;; Written by hand: no WRAPPED stamp, and * History as the last line,
    ;; with no newline after it.
    (with-temp-file "notes/T1.org"
      (insert "#+TITLE: T1 A task\n* Current\nBy hand.\n* History"))
    (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "Next: ship.\n"))
    (should (equal (mbork-tasks-test--file "notes/T1.org")
                   (concat "#+TITLE: T1 A task\n"
                           "* Current\n:PROPERTIES:\n"
                           ":WRAPPED:  [2026-12-11 Fri 10:30]\n:WRAPPED_BY: tester\n"
                           ":END:\nNext: ship.\n"
                           "* History\n"
                           "** ? ?\nBy hand.\n")))))

(ert-deftest mbork-tasks-test-resume-last-wrapped ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "One")
    (mbork-tasks-test--ok "add" "Two")
    (should (equal (car (mbork-tasks-test--run "resume")) 1))
    (cl-letf (((symbol-function 'mbork-tasks--now)
               (lambda () (encode-time '(0 0 12 11 12 2026 nil -1 nil)))))
      (mbork-tasks-test--ok "wrap" "T2" (mbork-tasks-test--write-text "Two, later.\n")))
    (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "One, earlier.\n"))
    (should (string-prefix-p "T2 " (mbork-tasks-test--ok "resume")))
    (should (string-match-p "One, earlier" (mbork-tasks-test--ok "resume" "T1")))
    (mbork-tasks-test--ok "add" "Three")
    (should (string-match-p "No notes yet" (mbork-tasks-test--ok "resume" "T3")))))

(ert-deftest mbork-tasks-test-lint-orphan-notes ()
  (mbork-tasks-test--in-dir
    (make-directory "notes")
    (with-temp-file "notes/T9.org" (insert "* Current\n* History\n"))
    (should (equal (mbork-tasks-test--ok "lint") "notes/T9.org:1: warning: notes of no task\n"))))

;;;; Committing

(defun mbork-tasks-test--output (program &rest args)
  "The output of PROGRAM run with ARGS."
  (with-temp-buffer
    (apply #'call-process program nil t nil args)
    (buffer-string)))

(ert-deftest mbork-tasks-test-commit-to-rcs ()
  (mbork-tasks-test--in-dir
    (should (file-exists-p "RCS/TODO.org,v"))
    (mbork-tasks-test--ok "add" "A task")
    (should (string-match-p "total revisions: 2"
                            (mbork-tasks-test--output "rlog" "-h" "BACKLOG.org")))
    (should (string-match-p "Added T1 to BACKLOG.org"
                            (mbork-tasks-test--output "rlog" "BACKLOG.org")))
    (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "Next.\n"))
    (should (file-exists-p "notes/RCS/T1.org,v"))
    (should (equal mbork-tasks-test--stderr ""))
    (should (equal (mbork-tasks-test--ok "commit") "Nothing committed\n"))
    (mbork-tasks-test--insert-tasks "TODO.org" "Hand-written note under Tasks.\n")
    (should (equal (mbork-tasks-test--ok "commit" "By hand") "Committed the task files\n"))
    (should (string-match-p "total revisions: 2"
                            (mbork-tasks-test--output "rlog" "-h" "TODO.org")))))

(ert-deftest mbork-tasks-test-commit-to-git ()
  (mbork-tasks-test--in-temp-dir dir "mbork-tasks-team"
    (call-process "git" nil nil nil "init" "--quiet")
    (with-temp-file "unrelated.txt" (insert "staged, not ours\n"))
    (call-process "git" nil nil nil "add" "unrelated.txt")
    (mbork-tasks-test--ok "init" dir)
    (should-not (file-exists-p "RCS"))
    (mbork-tasks-test--ok "add" "A task")
    (should (equal (mbork-tasks-test--output "git" "log" "--format=%s")
                   (format "Added T1 to BACKLOG.org\n%s %s\n"
                           "Created TODO.org, BACKLOG.org, CLOSED.org in"
                           (abbreviate-file-name dir))))
    ;; Only the task files were committed.
    (should (equal (mbork-tasks-test--output "git" "status" "--short")
                   "A  unrelated.txt\n"))
    (mbork-tasks-test--insert-tasks "TODO.org" "Hand-written note under Tasks.\n")
    (should (equal (mbork-tasks-test--ok "commit" "Note" "by" "hand")
                   "Committed the task files\n"))
    (should (equal (mbork-tasks-test--output "git" "log" "-1" "--format=%s")
                   "Note by hand\n"))
    (should (equal (mbork-tasks-test--ok "commit") "Nothing committed\n"))
    ;; From a subdirectory of the task repository.
    (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "Next.\n"))
    (let ((default-directory (expand-file-name "notes/" dir)))
      (should (string-prefix-p "T1 in BACKLOG.org" (mbork-tasks-test--ok "show" "T1"))))
    ;; A notes file deleted by hand: the deletion is committed.
    (delete-file "notes/T1.org")
    (should (equal (mbork-tasks-test--ok "commit" "Drop" "notes")
                   "Committed the task files\n"))
    (should (equal (mbork-tasks-test--output "git" "ls-files" "notes") ""))))

(ert-deftest mbork-tasks-test-no-commit-inside-a-project ()
  (mbork-tasks-test--in-repo
    (call-process "git" nil nil nil "init" "--quiet")
    (mbork-tasks-test--ok "init")
    (should (string-match-p "Git does not ignore" mbork-tasks-test--stderr))
    (delete-directory "tester.local/tasks/RCS" t)
    (mbork-tasks-test--ok "add" "A task")
    (should (string-match-p "not committed" mbork-tasks-test--stderr))
    (should (equal (mbork-tasks-test--ok "commit") "Nothing committed\n"))
    (should (string-match-p "does not have any commits yet"
                            (mbork-tasks-test--output "git" "log")))))

;;;; Renumbering

(defun mbork-tasks-test--task (id title created &optional blocked-by)
  "The Org text of a task, as a merge might bring it in."
  (format (concat "** TODO %s %s\n:PROPERTIES:\n:CREATED: [2026-12-%s]\n"
                  ":CREATED_BY: tester\n%s:END:\nDone when: done.\n")
          id title created
          (if blocked-by (format ":BLOCKED_BY: %s\n" blocked-by) "")))

(ert-deftest mbork-tasks-test-renumber-duplicate ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--insert-tasks
     "BACKLOG.org"
     (concat (mbork-tasks-test--task "T1" "Mine" "10 Thu")
             (mbork-tasks-test--task "T2" "Depends" "10 Thu" "T1")
             (mbork-tasks-test--task "T1" "Theirs" "11 Fri")))
    (make-directory "notes")
    (with-temp-file "notes/T1.org" (insert "* Current\n* History\n"))
    ;; Other commands refuse to write over the duplicate.
    (should (equal (car (mbork-tasks-test--run "add" "New")) 1))
    (let ((out (mbork-tasks-test--ok "renumber" "T1")))
      (should (string-match-p "Renumbered T1 to T3 (BACKLOG.org:" out))
      (should (string-match-p "BLOCKED_BY of T2 names T1: check" out))
      (should (string-match-p "notes/T1.org left alone" out)))
    (let ((backlog (mbork-tasks-test--file "BACKLOG.org")))
      (should (string-match-p "^\\*\\* TODO T1 Mine$" backlog))
      (should (string-match-p "^\\*\\* TODO T3 Theirs$" backlog))
      (should (string-match-p "^:BLOCKED_BY: T1$" backlog)))
    (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))))

(ert-deftest mbork-tasks-test-renumber-single ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--insert-tasks
     "BACKLOG.org"
     (concat (mbork-tasks-test--task "T1" "Mine" "10 Thu")
             (mbork-tasks-test--task "T2" "Depends" "10 Thu" "T1")))
    (mbork-tasks-test--ok "wrap" "T1" (mbork-tasks-test--write-text "Next.\n"))
    (should (equal (car (mbork-tasks-test--run "renumber" "T1" "T2")) 1))
    (mbork-tasks-test--ok "renumber" "T1" "T10")
    (should (string-match-p "^:BLOCKED_BY: +T10$" (mbork-tasks-test--file "BACKLOG.org")))
    (should (file-exists-p "notes/T10.org"))
    (should-not (file-exists-p "notes/T1.org"))
    (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))))

;;;; Completion

(defun mbork-tasks-test--complete (&rest words)
  "The completions bash offers for WORDS, the last one being completed.
The script is the one `mbork-tasks completion bash' prints."
  (let ((script (mbork-tasks-test--write-text (mbork-tasks-test--ok "completion" "bash"))))
    (split-string
     (mbork-tasks-test--output
      "bash" "-c"
      (format "source %s; COMP_WORDS=(%s); COMP_CWORD=%d; _mbork_tasks; %s"
              (shell-quote-argument script)
              (mapconcat #'shell-quote-argument (cons "mbork-tasks" words) " ")
              (length words)
              "printf '%s\\n' \"${COMPREPLY[@]}\""))
     "\n" t)))

(ert-deftest mbork-tasks-test-completion ()
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "One")
    (mbork-tasks-test--ok "add" "--priority" "A" "Two")
    (mbork-tasks-test--ok "state" "T2" "started")
    (should (equal (mbork-tasks-test--complete "st") '("state" "status")))
    (should (equal (mbork-tasks-test--complete "show" "") '("T2" "T1")))
    (should (equal (mbork-tasks-test--complete "state" "T1" "IN") '("IN-REVIEW")))
    (should (equal (mbork-tasks-test--complete "add" "--pr") '("--priority")))
    (should (equal (mbork-tasks-test--complete "add" "--t") '("--todo" "--tags")))
    (should (equal (mbork-tasks-test--complete "set" "T1" "SL") '("SLOC" "SLOC_ACTUAL")))
    (should (equal (mbork-tasks-test--complete "ren") '("renumber")))
    (should (equal (mbork-tasks-test--complete "add" "--priority" "") '("A" "B" "C")))
    (let ((script (mbork-tasks-test--ok "completion" "bash")))
      (should (string-match-p "complete -F _mbork_tasks mbork-tasks" script))
      (should-not (string-match-p "{{" script)))
    (should (equal (car (mbork-tasks-test--run "completion" "fish")) 1))))

(defun mbork-tasks-test--zsh-complete (line)
  "The completions an interactive zsh offers at the end of LINE, sorted.
The script is the one `mbork-tasks completion zsh' prints, loaded after
compinit, without bashcompinit; completion-test.zsh drives the shell."
  (let ((script (mbork-tasks-test--write-text (mbork-tasks-test--ok "completion" "zsh"))))
    (sort (delete-dups
           (split-string
            (mbork-tasks-test--output
             "timeout" "20" "zsh" "-f"
             (expand-file-name "completion-test.zsh" mbork-tasks-directory)
             script line)
            "\n" t)))))

(ert-deftest mbork-tasks-test-zsh-completion ()
  (skip-unless (and (executable-find "zsh") (executable-find "timeout")
                    (eq 0 (call-process "zsh" nil nil nil "-f" "-c" "zmodload zsh/zpty"))))
  (mbork-tasks-test--in-dir
    (mbork-tasks-test--ok "add" "One")
    (mbork-tasks-test--ok "add" "--priority" "A" "Two")
    (let ((script (mbork-tasks-test--ok "completion" "zsh")))
      (should (string-match-p "compdef _mbork_tasks mbork-tasks" script))
      (should-not (string-match-p "{{" script))
      (should-not (string-match-p "bashcompinit" script)))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks st") '("state" "status")))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks add --t") '("--tags" "--todo")))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks show ") '("T1" "T2")))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks add --blocked-by ")
                   '("T1" "T2")))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks state T1 IN") '("IN-REVIEW")))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks set T1 SL")
                   '("SLOC" "SLOC_ACTUAL")))
    (should (equal (mbork-tasks-test--zsh-complete "mbork-tasks add --priority ")
                   '("A" "B" "C")))))

(ert-deftest mbork-tasks-test-usage ()
  (mbork-tasks-test--in-dir
    (dolist (case '(("status" "usage: mbork-tasks status\n")
                    ("show" "usage: mbork-tasks show ID")
                    ("init" "usage: mbork-tasks init [--project NAME] [DIR]")
                    ("completion" "usage: mbork-tasks completion bash|zsh")))
      (let ((result (mbork-tasks-test--run (car case) "1" "2" "3")))
        (should (equal (car result) 1))
        (should (string-match-p (regexp-quote (cadr case)) mbork-tasks-test--stderr))))
    (should (equal (car (mbork-tasks-test--run "add")) 1))
    (should (string-match-p (regexp-quote "usage: mbork-tasks add [OPTIONS] TITLE")
                            mbork-tasks-test--stderr))
    ;; A name not in the table is a mistake in the code: a plain error,
    ;; not a refused command.
    (should (eq (car (should-error (mbork-tasks--usage-error "nosuch"))) 'error))))

(ert-deftest mbork-tasks-test-constants-match-the-template ()
  (let ((template (mbork-tasks--file-string mbork-tasks-template))
        (keywords nil)
        (start 0))
    (while (string-match mbork-tasks-keyword-line-re template start)
      (cl-pushnew (upcase (match-string 1 template)) keywords :test #'equal)
      (setq start (match-end 0)))
    (should (equal (sort keywords #'string<)
                   (sort (copy-sequence mbork-tasks-file-keywords) #'string<)))
    ;; #+PRIORITIES: the highest, the lowest, the default.
    (should (string-match "^#\\+PRIORITIES: \\([A-Z]\\) \\([A-Z]\\) \\([A-Z]\\)$" template))
    (let ((highest (string-to-char (match-string 1 template)))
          (lowest (string-to-char (match-string 2 template)))
          (default (match-string 3 template)))
      (should (equal mbork-tasks-priorities
                     (mapcar #'char-to-string (number-sequence highest lowest))))
      (should (member default mbork-tasks-priorities)))))

;;;; The CLI

(ert-deftest mbork-tasks-test-cli-wrapper ()
  (mbork-tasks-test--in-dir
    (with-temp-buffer
      (let ((code (call-process (expand-file-name "mbork-tasks" mbork-tasks-directory)
                                nil t nil "lint")))
        (should (equal code 0))
        (should (equal (buffer-string) "Lint: clean\n"))))
    (with-temp-buffer
      (should (equal (call-process (expand-file-name "mbork-tasks" mbork-tasks-directory)
                                   nil t nil "--version")
                     1)))))

(ert-deftest mbork-tasks-test-cli-concurrent-adds ()
  (mbork-tasks-test--in-dir
    (let* ((count 6)
           (processes
            (mapcar (lambda (n)
                      (start-process (format "add-%d" n) nil
                                     (expand-file-name "mbork-tasks" mbork-tasks-directory)
                                     "add" (format "Task %d" n)))
                    (number-sequence 1 count))))
      (while (seq-some #'process-live-p processes)
        (accept-process-output nil 0.05))
      (should (seq-every-p (lambda (process) (eq (process-exit-status process) 0)) processes))
      (let ((backlog (mbork-tasks-test--file "BACKLOG.org")))
        (dolist (n (number-sequence 1 count))
          (should (string-match-p (format "^\\*\\* TODO T%d Task" n) backlog)))))))

(provide 'mbork-tasks-test)

;;; mbork-tasks-test.el ends here

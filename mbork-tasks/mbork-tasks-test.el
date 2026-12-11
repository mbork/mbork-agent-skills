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

(defmacro mbork-tasks-test--in-dir (&rest body)
  "Run BODY in a fresh task directory, as user tester, at a fixed time."
  (declare (indent 0) (debug t))
  `(let* ((dir (file-name-as-directory (make-temp-file "mbork-tasks-test" t)))
          (default-directory dir)
          (process-environment (cons "MBORK_TASKS_USER" process-environment)))
     (unwind-protect
         (cl-letf (((symbol-function 'user-login-name) (lambda (&rest _) "tester"))
                   ((symbol-function 'mbork-tasks--now)
                    (lambda () (encode-time '(0 30 10 11 12 2026 nil nil t)))))
           (mbork-tasks-test--ok "init" dir)
           ,@body)
       (delete-directory dir t))))

(defun mbork-tasks-test--file (name)
  "The contents of the task file NAME."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name default-directory))
    (buffer-string)))

(defun mbork-tasks-test--insert-tasks (name text)
  "Insert TEXT right after the * Tasks headline of the task file NAME."
  (let ((path (expand-file-name name default-directory)))
    (with-temp-file path
      (insert-file-contents path)
      (goto-char (point-min))
      (re-search-forward "^\\* Tasks\n")
      (insert text))))

;;;; Init and the task directory

(ert-deftest mbork-tasks-test-init-creates-clean-files ()
  (mbork-tasks-test--in-dir
    (should (string-match-p "ASSIGNEE_ALL tester" (mbork-tasks-test--file "TODO.org")))
    (should (string-match-p "=BACKLOG.org=, holds" (mbork-tasks-test--file "BACKLOG.org")))
    (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))))

(ert-deftest mbork-tasks-test-init-refuses-existing-files ()
  (mbork-tasks-test--in-dir
    (should (equal (car (mbork-tasks-test--run "init" dir)) 1))))

(ert-deftest mbork-tasks-test-private-directory ()
  (let* ((root (file-name-as-directory (make-temp-file "mbork-tasks-repo" t)))
         (default-directory root))
    (unwind-protect
        (cl-letf (((symbol-function 'user-login-name) (lambda (&rest _) "janek")))
          (make-directory (expand-file-name ".git" root))
          (should (equal (car (mbork-tasks-test--run "lint")) 1))
          (mbork-tasks-test--ok "init")
          (should (file-exists-p (expand-file-name "janek.local/tasks/TODO.org" root)))
          (should (equal (mbork-tasks-test--ok "lint") "Lint: clean\n"))
          (make-directory (expand-file-name "other.local" root))
          (should (equal (car (mbork-tasks-test--run "lint")) 1))
          (should (string-match-p "several private" mbork-tasks-test--stderr)))
      (delete-directory root t))))

(ert-deftest mbork-tasks-test-locked-file ()
  (mbork-tasks-test--in-dir
    (make-symbolic-link "tester@host.1234" (expand-file-name ".#TODO.org" dir))
    (should (equal (car (mbork-tasks-test--run "lint")) 2))))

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
             "** TODO no ID\n"))
    (let* ((result (mbork-tasks-test--run "lint"))
           (out (cadr result)))
      (should (equal (car result) 1))
      (dolist (expected '("STARTED in BACKLOG.org" "CREATED_BY janek is not in ASSIGNEE_ALL"
                          "BLOCKED_BY names T9" "tasks are flat" "T1 is also at"
                          "no task ID" "no CREATED property"))
        (should (string-match-p (regexp-quote expected) out))))))

(ert-deftest mbork-tasks-test-lint-config-must-match ()
  (mbork-tasks-test--in-dir
    (let ((path (expand-file-name "CLOSED.org" dir)))
      (with-temp-file path
        (insert-file-contents path)
        (goto-char (point-min))
        (re-search-forward "WIP_K 3")
        (replace-match "WIP_K 4")))
    (should (string-match-p "Config differs" (cadr (mbork-tasks-test--run "lint"))))))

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

(provide 'mbork-tasks-test)

;;; mbork-tasks-test.el ends here

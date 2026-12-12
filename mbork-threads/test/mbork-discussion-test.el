;;; mbork-discussion-test.el --- Tests for mbork-discussion.el  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run with:
;;
;;   emacs -Q --batch -l mbork-threads/mbork-threads.el \
;;     -l mbork-threads/test/mbork-discussion-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'mbork-discussion)

;;;; Helpers

(defun mbork-discussion-test--thread (entries)
  "A thread with ENTRIES entries of three lines each: 1 + 3 * ENTRIES lines."
  (concat "** TO-MBORK A question\n"
          (mapconcat (lambda (n)
                       (format "- claude [2026-12-12 Sat 10:%02d] Entry %d.\n  More.\n  More.\n"
                               n n))
                     (number-sequence 1 entries))))

(defmacro mbork-discussion-test--with-thread (entries &rest body)
  "Run BODY in a discussion buffer with a thread of ENTRIES entries.
The buffer is shown in the selected window, point on the thread's headline."
  (declare (indent 1))
  `(save-window-excursion
     (with-temp-buffer
       (insert "#+TODO: TO-CLAUDE(c) AGREED(y) TO-MBORK | CLOSED(x)\n\n* Section\n"
               (mbork-discussion-test--thread ,entries)
               "* Another section\n")
       (org-mode)
       (set-window-buffer (selected-window) (current-buffer))
       (goto-char (point-min))
       (re-search-forward "^\\*\\* ")
       (beginning-of-line)
       (org-fold-show-subtree)
       ,@body)))

(defun mbork-discussion-test--folded ()
  "For each entry of the thread at point, t if it is folded."
  (mapcar (lambda (pos)
            (save-excursion
              (goto-char pos)
              (and (invisible-p (line-beginning-position 2)) t)))
          (mbork-discussion--entries (point-marker))))

;;;; Folding to fit

(ert-deftest mbork-discussion-test-fold-fits ()
  "A thread that fits keeps every entry unfolded."
  (mbork-discussion-test--with-thread 5
    (mbork-discussion--fold-to-fit (point-marker) 16)
    (should (equal (mbork-discussion-test--folded) '(nil nil nil nil nil)))))

(ert-deftest mbork-discussion-test-fold-oldest ()
  "A longer thread gets as few oldest entries folded as it needs."
  (mbork-discussion-test--with-thread 5
    (mbork-discussion--fold-to-fit (point-marker) 13)
    (should (equal (mbork-discussion-test--folded) '(t t nil nil nil)))
    (should (= (mbork-discussion--thread-lines (point-marker)) 12))))

(ert-deftest mbork-discussion-test-fold-last-two ()
  "The last two entries stay unfolded even when the thread does not fit."
  (mbork-discussion-test--with-thread 5
    (mbork-discussion--fold-to-fit (point-marker) 5)
    (should (equal (mbork-discussion-test--folded) '(t t t nil nil)))))

(ert-deftest mbork-discussion-test-fold-few-entries ()
  "A thread of at most two entries folds nothing, however short the window."
  (dolist (entries '(0 1 2))
    (mbork-discussion-test--with-thread entries
      (mbork-discussion--fold-to-fit (point-marker) 1)
      (should (equal (mbork-discussion-test--folded) (make-list entries nil))))))

(ert-deftest mbork-discussion-test-fold-blank-line ()
  "The blank line below a thread counts: the thread fits only with it shown."
  (mbork-discussion-test--with-thread 5
    (save-excursion
      (org-end-of-subtree t t)
      (insert "\n"))
    (mbork-discussion--fold-to-fit (point-marker) 17)
    (should (equal (mbork-discussion-test--folded) '(nil nil nil nil nil)))
    (mbork-discussion--fold-to-fit (point-marker) 16)
    (should (equal (mbork-discussion-test--folded) '(t nil nil nil nil)))))

;;;; Scroll margin

(ert-deftest mbork-discussion-test-scroll-margin ()
  "The margin is `scroll-margin', clamped as redisplay clamps it."
  (let ((maximum-scroll-margin 0.25))
    (let ((scroll-margin 0))
      (should (= (mbork-discussion--scroll-margin 40) 0)))
    (let ((scroll-margin 3))
      (should (= (mbork-discussion--scroll-margin 40) 3))
      (should (= (mbork-discussion--scroll-margin 8) 2)))
    (let ((scroll-margin 100))
      (should (= (mbork-discussion--scroll-margin 40) 10)))))

(provide 'mbork-discussion-test)

;;; mbork-discussion-test.el ends here

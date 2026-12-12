;;; mbork-threads.el --- Load the Elisp of the mbork-threads skill  -*- lexical-binding: t; -*-

;;; Commentary:

;; The one file to load: it puts this directory on `load-path' and
;; requires every part of the skill.  The skill's batch commands load it
;; too, so each of them sees every workflow.
;;
;; Using it from Emacs:
;;
;; - Load it from the init file, from where the skill is installed (the
;;   harness file in harness/ says where):
;;
;;     (load "<skills-dir>/mbork-threads/mbork-threads.el")
;;
;;   It binds C-c r globally to a menu whose columns appear only where
;;   they apply; C-c r ? describes every key.
;;
;; - The loop in any discussion file (the files under mbork.local/):
;;   C-c r n jumps to the next thread waiting on you (TO-MBORK), folding
;;   its oldest entries so that it fits the window; C-c r r
;;   replies in the thread at point and flips it to TO-CLAUDE, C-c r x
;;   closes it when you agree; C-c r q asks a new question, in the file
;;   or, from a source buffer, about point.  When done, C-c r g saves the
;;   file and copies "/ping-pong <file>": paste it at the *start* of a
;;   message to Claude Code, which runs slash commands only there.
;;   C-c r w lists what waits on you in every file: threads, and a
;;   blind review's undecided and fixed findings.
;;
;; - A human review (mbork.local/human-reviews/human-review.org): C-c r v
;;   visits it from anywhere in the repository; C-c r n opens the next unread item
;;   with its code in the other window, C-c r d marks it read and opens
;;   the next; stage what you have read in Magit; C-c r q asks about the
;;   code at point; C-c r c copies the commit message.
;;
;; - A blind review: C-c r b visits the newest; C-c r n walks the
;;   undecided findings; C-c r f marks one FIX (choosing among several
;;   fixes when it offers them), C-c r W sets WONTFIX and C-c r I
;;   INVALID, each asking why, C-c r L sets LATER, C-c r R records or
;;   changes why; once claude has set FIXED, C-c r k accepts the fix.
;;
;; - C-c r l lints the file and C-c r s lists what is not settled yet.

;;; Code:

(add-to-list 'load-path (file-name-directory (or load-file-name buffer-file-name)))

(require 'mbork-discussion)
(require 'mbork-human-review)
(require 'mbork-blind-review)

(provide 'mbork-threads)

;;; mbork-threads.el ends here

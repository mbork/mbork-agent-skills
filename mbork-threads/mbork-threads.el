;;; mbork-threads.el --- Load the Elisp of the mbork-threads skill  -*- lexical-binding: t; -*-

;;; Commentary:

;; The one file to load: it puts this directory on `load-path' and
;; requires every part of the skill.  The skill's batch commands load it
;; too, so each of them sees every workflow.

;;; Code:

(add-to-list 'load-path (file-name-directory (or load-file-name buffer-file-name)))

(require 'mbork-discussion)
(require 'mbork-human-review)
(require 'mbork-blind-review)

(provide 'mbork-threads)

;;; mbork-threads.el ends here

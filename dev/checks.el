;;; checks.el --- Code checks for the developers of autoslip-roam -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Blaine Mooers
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Author: Blaine Mooers
;; Assisted-by: Claude:claude-opus-5-5

;;; Commentary:

;; The targets `make lint', `make format', `make format-check', and
;; `make coverage' call the functions in this file.  It is a tool for
;; developers and not a part of the package.
;;
;; Each function takes the names of the files to check from the command
;; line.  Each check prints its findings as FILE:LINE: TEXT and makes
;; Emacs exit with the status 1 when there are any.

;;; Code:

(require 'cl-lib)
(require 'checkdoc)
(require 'package)

(declare-function package-lint-buffer "package-lint")

(defvar autoslip-checks--problems 0
  "Number of problems found so far.")

(defun autoslip-checks--report (file line text)
  "Print TEXT as a problem in FILE at LINE and count it."
  (setq autoslip-checks--problems (1+ autoslip-checks--problems))
  (princ (format "%s:%s: %s\n" file (or line "?") text)))

(defun autoslip-checks--exit ()
  "Leave Emacs.  The status is 1 when there were problems and 0 otherwise."
  (princ (format "%d problem(s) found.\n" autoslip-checks--problems))
  (kill-emacs (if (zerop autoslip-checks--problems) 0 1)))

(defmacro autoslip-checks--each-file (file &rest body)
  "Run BODY in a buffer for each file on the command line, bound to FILE."
  (declare (indent 1))
  `(dolist (,file (prog1 command-line-args-left
                    (setq command-line-args-left nil)))
     (with-current-buffer (find-file-noselect ,file)
       (emacs-lisp-mode)
       ,@body)))

;;; ---------------------------------------------------------------------------
;;; Linters

(defun autoslip-checks--checkdoc (file)
  "Check the documentation strings of the current buffer, which visits FILE."
  (let ((checkdoc-autofix-flag 'never)
        (checkdoc-spellcheck-documentation-flag nil)
        ;; Older versions of Emacs take any verb form, such as "holds" in
        ;; a later sentence, for a mistake.
        (checkdoc-verb-check-experimental-flag nil)
        (checkdoc-create-error-function
         (lambda (text start _end &optional _unfixable)
           (autoslip-checks--report
            file (and start (line-number-at-pos start)) text)
           nil)))
    (checkdoc-current-buffer t)))

(defun autoslip-checks--fake-archive ()
  "Tell package.el that the dependencies can be installed.
The check runs without a network connection, so package-lint cannot see
the archives and would report every dependency."
  (dolist (name '(org-roam transient autoslip-roam))
    (push (list name (package-desc-create
                      :name name :version '(99) :archive "none"))
          package-archive-contents)))

(defun autoslip-checks--package-lint (file)
  "Run package-lint in the current buffer, which visits FILE."
  (pcase-dolist (`(,line ,_column ,type ,text) (package-lint-buffer))
    (autoslip-checks--report file line (format "%s: %s" type text))))

(defun autoslip-checks-lint ()
  "Run checkdoc on every file, and package-lint on the package files.
The names of the test files begin with test- and those of the developer
tools with dev/.  They are not packages, so package-lint skips them."
  (let ((package-lint-available (require 'package-lint nil t)))
    (unless package-lint-available
      (princ "package-lint was not found, so only checkdoc runs.\n"))
    (autoslip-checks--fake-archive)
    (autoslip-checks--each-file file
      (autoslip-checks--checkdoc file)
      (when (and package-lint-available
                 (not (string-match-p "\\`\\(?:test-\\|dev/\\)" file)))
        (autoslip-checks--package-lint file)))
    (autoslip-checks--exit)))

;;; ---------------------------------------------------------------------------
;;; Formatter

(defun autoslip-checks--format-buffer ()
  "Indent the current buffer with spaces and remove trailing white space.
The macros that the file defines must be loaded, because their
declarations decide how a call is indented."
  (setq indent-tabs-mode nil)
  (let ((inhibit-message t))
    ;; A tab inside a string can be meant, so only indentation changes.
    (indent-region (point-min) (point-max))
    (delete-trailing-whitespace)))

(defun autoslip-checks-format ()
  "Format every file on the command line."
  (autoslip-checks--each-file file
    (autoslip-checks--format-buffer)
    (when (buffer-modified-p)
      (let ((make-backup-files nil))
        (save-buffer))
      (princ (format "Formatted %s\n" file)))))

(defun autoslip-checks-format-check ()
  "Report the first line of every file that the formatter would change."
  (autoslip-checks--each-file file
    (let ((before (split-string (buffer-string) "\n")))
      (autoslip-checks--format-buffer)
      (let ((line (cl-mismatch before (split-string (buffer-string) "\n")
                               :test #'string=)))
        (when line
          (autoslip-checks--report
           file (1+ line) "not formatted, run `make format'")))
      (set-buffer-modified-p nil)))
  (autoslip-checks--exit))

;;; ---------------------------------------------------------------------------
;;; Function coverage

(defun autoslip-checks--functions ()
  "Return the functions of the package that are not keys or aliases."
  (let (functions)
    (mapatoms
     (lambda (symbol)
       (when (and (string-match-p "\\`autoslip-\\(?:roam\\|subtree\\)"
                                  (symbol-name symbol))
                  (fboundp symbol)
                  (not (macrop symbol))
                  (not (symbolp (symbol-function symbol))))
         (push symbol functions))))
    (sort functions #'string<)))

(defun autoslip-checks-coverage ()
  "Run all loaded tests and list the functions that no test calls."
  (let ((called (make-hash-table))
        (functions (autoslip-checks--functions)))
    (dolist (function functions)
      (advice-add function :before
                  (lambda (&rest _) (puthash function t called))
                  '((name . autoslip-checks-coverage) (depth . -100))))
    (let ((stats (ert-run-tests-batch t))
          (missed (cl-remove-if (lambda (function) (gethash function called))
                                functions)))
      (princ (format "\n%d of %d functions are called by the tests.\n"
                     (- (length functions) (length missed))
                     (length functions)))
      (dolist (function missed)
        (princ (format "  not called: %s\n" function)))
      (kill-emacs (if (zerop (ert-stats-completed-unexpected stats)) 0 1)))))

(provide 'checks)

;;; checks.el ends here

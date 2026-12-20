;;; autoslip-roam.el --- Automatic folgezettel backlink generation for org-roam -*- lexical-binding: t; -*-

;; Copyright (C) 2025

;; Author: Blaine Mooers
;; Version: 3.2.1
;; Package-Requires: ((emacs "27.1") (org-roam "2.0"))
;; Keywords: org-mode, org-roam, zettelkasten, folgezettel
;; URL: https://github.com/MooersLab/autoslip-roam

;;; Commentary:

;; This package provides automatic backlink generation for org-roam notes
;; that use folgezettel indexing (e.g., 1.2a3c5d7a, 1.13aa, 1.2a15).
;;
;; When you create a new note with a folgezettel in its title, this package
;; will automatically:
;; 1. Parse the folgezettel to identify the parent note's address
;; 2. Search the org-roam database for the parent note
;; 3. Insert a backlink to the parent note under "** Parent Note" in the child
;; 4. Insert a forward link to the child note under "** Child Notes" in the parent
;;
;; When using `autoslip-roam-insert-next-child' to create a child note:
;; - The parent node is stored before capture begins
;; - After the capture is finalized, bidirectional links are automatically created
;; - The child note gets a link to the parent under "** Parent Note"
;; - The parent note gets a link to the new child under "** Child Notes"
;;
;; Additionally, when you manually insert a link to another org-roam note,
;; this package will automatically create a reciprocal link in the target
;; note (bidirectional cross-linking).  This behavior can be controlled via
;; the `autoslip-roam-auto-crosslink' customization variable.
;;
;; Example folgezettel hierarchy:
;;   1.          - First note in chain (root; trailing period is canonical)
;;   1.2         - Second subtopic of note 1.
;;   1.13        - Thirteenth subtopic of note 1.
;;   1.13a       - First letter-indexed child of 1.13
;;   1.13b       - Second letter-indexed child of 1.13
;;   1.13aa      - 27th letter-indexed child of 1.13 (after z comes aa)
;;   1.13a2      - Second numeric child of 1.13a
;;   1.13a2b     - Second letter-indexed child of 1.13a2
;;
;; Parent-child relationships:
;;   1.   is parent of: 1.1, 1.2, 1.13, ...
;;   1.13 is parent of: 1.13a, 1.13b, ..., 1.13z, 1.13aa, 1.13ab, ...
;;   1.13a is parent of: 1.13a1, 1.13a2, 1.13a3, ..., 1.13a99, ..., 1.13a201, ...
;;   1.13a2 is parent of: 1.13a2a, 1.13a2b, ..., 1.13a2z, 1.13a2aa, ...
;;
;; Titles written in the legacy form "1 Crystallography" (no trailing period)
;; are still accepted; they are canonicalized to "1." on extraction so that
;; every internally produced address carries the expected period.
;;
;; Installation:
;; 1. Place this file in your load-path
;; 2. Add to your init.el:
;;    (require 'autoslip-roam)
;;    (autoslip-roam-mode 1)

;;; Code:

(require 'cl-lib)
(require 'org-roam)
(require 'org-roam-db)

(defgroup autoslip-roam nil
  "Automatic folgezettel backlink generation for org-roam."
  :group 'org-roam
  :prefix "autoslip-roam-")

(defcustom autoslip-roam-parent-link-description "Parent note"
  "Description text for automatically generated parent links."
  :type 'string
  :group 'autoslip-roam)

(defcustom autoslip-roam-child-link-description nil
  "Description text for automatically generated child links.
If nil, use the child note's title."
  :type '(choice (const :tag "Use child title" nil)
                 (string :tag "Custom description"))
  :group 'autoslip-roam)

(defcustom autoslip-roam-backlink-heading "Parent Note"
  "Heading under which to insert parent backlinks in child notes.
If nil, insert at the beginning of the buffer after properties."
  :type '(choice (const :tag "No heading" nil)
                 (string :tag "Heading name"))
  :group 'autoslip-roam)

(defcustom autoslip-roam-forward-link-heading "Child Notes"
  "Heading under which to insert child forward links in parent notes.
If nil, insert at the end of the buffer."
  :type '(choice (const :tag "At end of buffer" nil)
                 (string :tag "Heading name"))
  :group 'autoslip-roam)

(defcustom autoslip-roam-regex
  "\\(?:\\`\\|[^0-9a-z.]\\)\\([0-9]+\\(?:[.][0-9]+\\)?\\(?:[a-z]+\\(?:[0-9]+\\)?\\)*\\)\\(?:[^a-z0-9.]\\|[.]\\(?:[^0-9]\\|$\\)\\|$\\)"
  "Regular expression to match folgezettel patterns.
Matches patterns like: 1, 1., 1.2, 1.13, 1.2a, 1.2aa, 1.2a15, 1.2a3c5d7a
The first group holds the address.
An address has at most one period, the one after the root number, so a
string with a second period-number part such as 1.2.3 does not match at
all, neither as a whole nor in part (not as 1.2 and not as 2.3).
The pattern ensures complete matches by requiring the start of the string
or a character that is not alphanumeric and not a period before the
address, and a non-alphanumeric character or the end of the string after
it.  A period after the address is accepted only when no digit follows
it, as in the root title \"1. Topic\"."
  :type 'regexp
  :group 'autoslip-roam)

(defcustom autoslip-roam-auto-crosslink t
  "Automatically create bidirectional links when inserting cross-links.
When non-nil, inserting a link to another org-roam note will automatically
insert a reciprocal link in the target note."
  :type 'boolean
  :group 'autoslip-roam)

(defcustom autoslip-roam-crosslink-heading "Cross References"
  "Heading under which to insert reciprocal cross-links.
If nil, insert at the end of the buffer."
  :type '(choice (const :tag "At end of buffer" nil)
                 (string :tag "Heading name"))
  :group 'autoslip-roam)

(defcustom autoslip-roam-sync-db-before-queries t
  "Sync org-roam database before queries in interactive functions.
When non-nil, interactive commands will sync the org-roam database before
querying for parent nodes or checking for duplicates.  This ensures the most
current data is available but may add a slight delay.
Recommended: t (enabled) for best reliability."
  :type 'boolean
  :group 'autoslip-roam)

(defcustom autoslip-roam-link-storage 'headings
  "How to store parent and child links in notes.

Possible values:

`headings'    (default) Write visible org headings (\"Parent Note\",
              \"Child Notes\") into the body of each note with links
              beneath them.  This keeps the hierarchy legible even if
              the org-roam database is lost and is the best choice for
              workflows that mirror the slip-box on paper.

`properties'  Store the parent node ID in a top-level property drawer
              under `autoslip-roam-parent-property' and the
              child node IDs under
              `autoslip-roam-children-property'.  This leaves
              the body of each file free of automatic link text,
              which reduces noise and shrinks the surface area for
              merge conflicts in a synced or version-controlled vault.

Switching between the two modes does not migrate existing notes;
use `autoslip-roam-convert-link-storage' to do that."
  :type '(choice (const :tag "Visible headings (default)" headings)
                 (const :tag "Property drawer (quiet)" properties))
  :group 'autoslip-roam)

(defcustom autoslip-roam-parent-property "FZ_PARENT"
  "Property-drawer key used to store the parent node ID.
Only consulted when `autoslip-roam-link-storage' is `properties'."
  :type 'string
  :group 'autoslip-roam)

(defcustom autoslip-roam-children-property "FZ_CHILDREN"
  "Property-drawer key used to store child node IDs.
Only consulted when `autoslip-roam-link-storage' is `properties'.
The value is a comma-separated list of org-roam node IDs."
  :type 'string
  :group 'autoslip-roam)

(defcustom autoslip-roam-chain-heading "Chain of Thought"
  "Heading inserted above the chain-of-thought outline in a note.
Set to nil to insert the chain at point without a heading."
  :type '(choice (const :tag "No heading" nil) string)
  :group 'autoslip-roam)

(defcustom autoslip-roam-chain-crosslink-heading "Cross-linked Chains of Thought"
  "Heading used when inserting cross-linked chains of thought in a note."
  :type '(choice (const :tag "No heading" nil) string)
  :group 'autoslip-roam)

(defcustom autoslip-roam-rename-files-on-reparent t
  "Whether to rename files on disk when reparenting a note.
When non-nil, `autoslip-roam-reparent' and
`autoslip-roam-reparent-subtree' substitute the old folgezettel
with the new one in each affected file name, preserving extension and
directory.  When nil, only the in-file title is rewritten and the file
keeps its original name.  The rename is skipped for any file whose
basename does not contain the old folgezettel."
  :type 'boolean
  :group 'autoslip-roam)

(defcustom autoslip-roam-index-address "00.0"
  "Folgezettel address of the note that indexes the root notes.
`autoslip-roam-add-backlink-from-root-to-00-index' links a root note back to the
note whose title carries this address, for example
\"00.0 Index of indices\"."
  :type 'string
  :group 'autoslip-roam)

(defvar autoslip-roam--pending-parent-node nil
  "Stores the parent node when creating a child note via
`autoslip-roam-create-child' or `autoslip-roam-insert-next-child'.
This ensures the parent information is available when the capture hook fires.")

(defvar autoslip-roam--pending-child-title nil
  "Stores the full title of the child note being created.
Used to verify the correct note is being processed in the capture hook.")

(defun autoslip-roam--maybe-sync-db ()
  "Sync org-roam database if `autoslip-roam-sync-db-before-queries' is non-nil."
  (when autoslip-roam-sync-db-before-queries
    (org-roam-db-sync)))

;;; ============================================================================
;;; Addresses
;;; ============================================================================

(defun autoslip-roam--root-address-p (address)
  "Return non-nil if ADDRESS is a root: digits and an optional final period.
Both the canonical form \"1.\" and the legacy bare form \"1\" are accepted."
  (and (stringp address)
       (string-match-p "\\`[0-9]+\\.?\\'" address)))

(defun autoslip-roam--canonicalize-root (address)
  "Return ADDRESS with a trailing period if it is a bare-integer root.
Non-root addresses are returned unchanged.  The trailing period is the
canonical marker for a root note, matching the style used in numbered
outlines like \"1. Crystallography\"."
  (cond
   ((not (stringp address)) address)
   ((string-match-p "\\`[0-9]+\\'" address) (concat address "."))
   (t address)))

(defun autoslip-roam--parse-address (folgezettel)
  "Parse FOLGEZETTEL string and return the parent's address.

The pattern alternates between numbers and letters:
- Numbers after dots indicate subtopics
- Letters indicate alphabetic children
- Numbers after letters indicate numeric children

Root notes carry a trailing period (for example \"1.\").  The bare form
\"1\" is accepted for backward compatibility and treated as the same root.

Examples:
  1.2a3c5   -> 1.2a3c   (remove last number)
  1.13aa    -> 1.13     (remove all trailing letters)
  1.13a     -> 1.13     (remove all trailing letters)
  1.2a      -> 1.2      (remove all trailing letters)
  1.13      -> 1.       (remove the trailing dot-number, leaving canonical root)
  1.        -> nil      (no parent)
  1         -> nil      (no parent, legacy bare root)"
  (when (and folgezettel (string-match autoslip-roam-regex folgezettel))
    (cond
     ;; Ends with numbers after letters (e.g., "1.2a15" -> "1.2a")
     ((string-match "\\(.*[a-z]+\\)[0-9]+$" folgezettel)
      (match-string 1 folgezettel))
     ;; Ends with letters (e.g., "1.13aa" -> "1.13", "1.13a" -> "1.13")
     ((string-match "\\(.*?\\)[a-z]+$" folgezettel)
      (match-string 1 folgezettel))
     ;; Ends with numbers after a dot (e.g., "1.13" -> "1.")
     ((string-match "\\(.*\\)[.][0-9]+$" folgezettel)
      (concat (match-string 1 folgezettel) "."))
     ;; Anything else is a root ("1" or "1."), which has no parent.
     )))

(defun autoslip-roam--ancestor-p (addr fz)
  "Return non-nil when ADDR is a proper ancestor of FZ.

A string prefix will not answer this question.  \"1.14\" begins with
\"1.1\", yet the two are siblings: both are children of the root \"1.\".
Descent is decided by walking FZ up the parent chain that
`autoslip-roam--parse-address' defines, and asking whether ADDR is on it."
  (when (and (stringp addr) (stringp fz))
    (let ((target (autoslip-roam--canonicalize-root addr))
          (parent (autoslip-roam--parse-address fz)))
      (catch 'found
        (while parent
          (when (string= parent target)
            (throw 'found t))
          (let ((next (autoslip-roam--parse-address parent)))
            ;; Each step must shorten the address.  A malformed address that
            ;; parsed to itself would otherwise spin here forever.
            (setq parent (and next (< (length next) (length parent)) next))))
        nil))))

(defun autoslip-roam--extract-from-title (title)
  "Extract folgezettel pattern from TITLE string.
Returns the folgezettel if found, nil otherwise.
Bare-integer roots (\"1\") are canonicalized to \"1.\" so that every
address returned carries the expected trailing period at root."
  (when (and title (string-match autoslip-roam-regex title))
    (autoslip-roam--canonicalize-root (match-string 1 title))))

;;; ============================================================================
;;; Finding notes by address
;;; ============================================================================

(defun autoslip-roam--node-address (node)
  "Return the folgezettel address in the title of NODE, or nil.
NODE may be nil."
  (and node
       (autoslip-roam--extract-from-title (org-roam-node-title node))))

(defun autoslip-roam--find-node (address)
  "Return the first org-roam node whose title carries ADDRESS, or nil."
  (when address
    (seq-find (lambda (node)
                (equal (autoslip-roam--node-address node) address))
              (org-roam-node-list))))

;; Two names for one lookup.  Each call site reads better with its own
;; name, and autoslip-noter calls `autoslip-roam--index-exists-p'.
(defalias 'autoslip-roam--find-parent-node #'autoslip-roam--find-node)
(defun autoslip-roam-diagnose-address (address)
  "Diagnose issues with finding a folgezettel ADDRESS.
Shows what nodes exist and what folgezettel patterns are extracted from them."
  (interactive "sEnter folgezettel address to diagnose: ")
  (let ((nodes (org-roam-node-list))
        (found-nodes '()))
    (message "Diagnosing address: %s" address)
    (message "Searching through %d nodes..." (length nodes))
    (dolist (node nodes)
      (let* ((title (org-roam-node-title node))
             (fz (autoslip-roam--extract-from-title title)))
        (when fz
          (push (cons fz title) found-nodes)
          (when (string= fz address)
            (message "FOUND MATCH: '%s' extracted from title '%s'" fz title)))))
    (message "---")
    (message "All folgezettel patterns found in vault:")
    (dolist (pair (reverse found-nodes))
      (message "  %s -> %s" (car pair) (cdr pair)))
    (message "---")
    (unless (assoc address found-nodes)
      (message "No node found with folgezettel '%s'" address))))

(defun autoslip-roam--index-exists-p (address)
  "Check if a folgezettel ADDRESS already exists in the vault.
Returns the node if found, nil otherwise."
  (when address
    (let ((nodes (org-roam-node-list)))
      (catch 'found
        (dolist (node nodes)
          (let* ((title (org-roam-node-title node))
                 (fz (autoslip-roam--extract-from-title title)))
            (when (and fz (string= fz address))
              (throw 'found node))))
        nil))))

(defun autoslip-roam-check-duplicate-index (address)
  "Check if ADDRESS is already used and warn the user if so.
Returns t if the address is available, nil if it's already used.
Shows a warning popup if the address is already in use."
  (interactive "sEnter folgezettel address to check: ")
  ;; Sync database when called interactively
  (when (called-interactively-p 'any)
    (autoslip-roam--maybe-sync-db))
  (let ((existing-node (autoslip-roam--index-exists-p address)))
    (if existing-node
        (progn
          (display-warning
           'autoslip-roam
           (format "Duplicate index detected!\n\nThe folgezettel address '%s' is already used by:\n\n  \"%s\"\n\nPlease choose a different address."
                   address
                   (org-roam-node-title existing-node))
           :warning)
          nil)
      (when (called-interactively-p 'any)
        (message "Address '%s' is available." address))
      t)))

;;; ============================================================================
;;; Top-level property drawer
;;; ============================================================================

(defun autoslip-roam--get-top-property (key)
  "Return the value of top-level property KEY, or nil if not set."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "^:PROPERTIES:" nil t)
      (let ((end (save-excursion
                   (re-search-forward "^:END:" nil t))))
        (when (and end
                   (re-search-forward
                    (format "^:%s:[ \t]*\\(.*\\)$" (regexp-quote key))
                    end t))
          (let ((v (match-string 1)))
            (and v (not (string-empty-p v))
                 (replace-regexp-in-string "[ \t]+$" "" v))))))))

(defun autoslip-roam--set-top-property (key value)
  "Set the top-level property KEY to VALUE, creating the drawer if needed."
  (save-excursion
    (goto-char (point-min))
    (let ((has-drawer (save-excursion (re-search-forward "^:PROPERTIES:" nil t))))
      (unless has-drawer
        ;; Insert a drawer after leading #+keyword lines
        (while (and (not (eobp)) (looking-at "^#\\+"))
          (forward-line 1))
        (insert ":PROPERTIES:\n:END:\n")))
    (goto-char (point-min))
    (re-search-forward "^:PROPERTIES:" nil t)
    (let ((end (save-excursion (re-search-forward "^:END:" nil t))))
      (if (re-search-forward
           (format "^:%s:.*$" (regexp-quote key)) end t)
          (replace-match (format ":%s: %s" key value) t t)
        (goto-char end)
        (beginning-of-line)
        (insert (format ":%s: %s\n" key value))))))

(defun autoslip-roam--children-property-ids ()
  "Return the list of child IDs stored in the children property, or nil."
  (let ((raw (autoslip-roam--get-top-property
              autoslip-roam-children-property)))
    (when (and raw (not (string-empty-p raw)))
      (split-string raw "[, ]+" t "[ \t]+"))))

(defun autoslip-roam--set-children-property-ids (ids)
  "Write IDS (a list) into the children property as a comma-separated list."
  (if ids
      (autoslip-roam--set-top-property
       autoslip-roam-children-property
       (string-join (delete-dups (copy-sequence ids)) ","))
    (autoslip-roam--delete-top-property
     autoslip-roam-children-property)))

(defun autoslip-roam--delete-top-property (key)
  "Remove the top-level property KEY from the current buffer, if present."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "^:PROPERTIES:" nil t)
      (let ((end (save-excursion (re-search-forward "^:END:" nil t))))
        (when (and end
                   (re-search-forward
                    (format "^:%s:.*$" (regexp-quote key)) end t))
          (let ((lb (line-beginning-position))
                (le (1+ (line-end-position))))
            (delete-region lb le)))))))

;;; ============================================================================
;;; Inserting links
;;; ============================================================================

(defun autoslip-roam--format-link (id description)
  "Return an org link to the node ID.
DESCRIPTION is left out when it is nil or empty."
  (if (and description (not (string-empty-p description)))
      (format "[[id:%s][%s]]" id description)
    (format "[[id:%s]]" id)))

(defun autoslip-roam--heading-regexp (heading)
  "Return a regexp that matches the start of HEADING at any level."
  (concat "^\\*+ " (regexp-quote heading)))

(defun autoslip-roam--section-end (&optional max-level)
  "Return the position where the section of the heading at point ends.
Point must be on the heading line.  The section runs to the next heading
with at most MAX-LEVEL stars, or to the next heading of any level when
MAX-LEVEL is nil, or else to the end of the buffer."
  (save-excursion
    (forward-line 1)
    (if (re-search-forward (if max-level
                               (format "^\\*\\{1,%d\\} " max-level)
                             "^\\*+ ")
                           nil t)
        (match-beginning 0)
      (point-max))))

(defun autoslip-roam--goto-or-create-heading (heading)
  "Search forward from point for HEADING and create it when it is missing.
Return non-nil when the heading was there, with point on its line.
Otherwise add the heading at the end of the buffer, leave point on the
empty line below it, and return nil."
  (or (re-search-forward (autoslip-roam--heading-regexp heading) nil t)
      (progn
        (goto-char (point-max))
        (unless (bolp) (insert "\n"))
        (insert "\n* " heading "\n")
        nil)))

(defun autoslip-roam--link-under-heading-p (id heading)
  "Return non-nil when the current buffer links to ID under HEADING.
The section of HEADING runs to the next heading of any level.  When
HEADING is nil, the whole buffer is searched."
  (let ((link (concat "\\[\\[id:" (regexp-quote id) "\\]")))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (if (null heading)
            (re-search-forward link nil t)
          (when (re-search-forward
                 (autoslip-roam--heading-regexp heading) nil t)
            (re-search-forward link (autoslip-roam--section-end) t)))))))

(defun autoslip-roam--insert-backlink-headings (parent-node)
  "Insert a visible parent link to PARENT-NODE in the current buffer.
Do nothing when the link is already there."
  (let ((parent-id (org-roam-node-id parent-node))
        (description (or autoslip-roam-parent-link-description
                         (org-roam-node-title parent-node))))
    (unless (autoslip-roam--link-under-heading-p
             parent-id autoslip-roam-backlink-heading)
      (save-excursion
        (goto-char (point-min))
        ;; Skip past file-level properties
        (while (and (not (eobp))
                    (or (looking-at "^#\\+")
                        (looking-at "^:[A-Z]+:")
                        (looking-at "^$")))
          (forward-line 1))
        (if autoslip-roam-backlink-heading
            (progn
              (autoslip-roam--goto-or-create-heading
               autoslip-roam-backlink-heading)
              (end-of-line)
              (insert "\n"))
          ;; No heading, insert right after properties
          (unless (bolp) (insert "\n")))
        (insert (autoslip-roam--format-link parent-id description) "\n")))))

(defun autoslip-roam--insert-backlink-properties (parent-node)
  "Record the parent link to PARENT-NODE in the top-level property drawer."
  (autoslip-roam--set-top-property autoslip-roam-parent-property
                                   (org-roam-node-id parent-node)))

(defun autoslip-roam--insert-backlink (parent-node)
  "Insert a backlink to PARENT-NODE in the current buffer.
Dispatches on `autoslip-roam-link-storage'."
  (pcase autoslip-roam-link-storage
    ('properties (autoslip-roam--insert-backlink-properties parent-node))
    (_           (autoslip-roam--insert-backlink-headings parent-node))))

(defun autoslip-roam--goto-end-of-link-list ()
  "Move point to where a new link line belongs under the heading at point.
Point must be on the heading line.  The section of the heading runs to
the next heading of any level or to the end of the buffer.  Point is
left at the beginning of the line that follows the last non-blank line
of the section, so a link inserted there lands at the bottom of the
list and any blank lines before the next heading stay below it.  When
the existing links are separated by blank lines, one blank line is
inserted first so the new link matches that layout."
  (let ((heading-end (line-end-position))
        spaced)
    (goto-char (autoslip-roam--section-end))
    (skip-chars-backward " \t\n" heading-end)
    (end-of-line)
    ;; The list is blank-line separated when the last entry is preceded
    ;; by a blank line that itself follows another entry (not the heading).
    (setq spaced
          (save-excursion
            (and (> (point) heading-end)
                 (zerop (forward-line -1))
                 (looking-at-p "^[ \t]*$")
                 (zerop (forward-line -1))
                 (> (point) heading-end))))
    (if (eobp)
        (insert "\n")
      (forward-char 1))
    (when spaced
      (insert "\n"))))

(defun autoslip-roam--insert-forward-link-headings (child-node parent-file)
  "Append a Child Notes heading entry for CHILD-NODE into PARENT-FILE.
The new link goes at the bottom of the list of links under the heading,
so the children stay in the order in which they were added.
Do nothing when the link is already there."
  (let ((child-id (org-roam-node-id child-node))
        (description (or autoslip-roam-child-link-description
                         (org-roam-node-title child-node))))
    (with-current-buffer (find-file-noselect parent-file)
      (unless (autoslip-roam--link-under-heading-p
               child-id autoslip-roam-forward-link-heading)
        (save-excursion
          (save-restriction
            (widen)
            (if autoslip-roam-forward-link-heading
                (progn
                  (goto-char (point-min))
                  (unless (autoslip-roam--goto-or-create-heading
                           autoslip-roam-forward-link-heading)
                    ;; Step back from below the new heading onto its line.
                    (forward-line -1))
                  (autoslip-roam--goto-end-of-link-list))
              ;; No heading, insert at end of buffer
              (goto-char (point-max))
              (unless (bolp) (insert "\n"))
              (insert "\n"))
            (insert (autoslip-roam--format-link child-id description) "\n")))
        (save-buffer)
        (org-roam-db-update-file parent-file)))))

(defun autoslip-roam--section-body-bounds ()
  "Return (BEG END) of the body of the section that contains point.
The body starts on the line after the nearest heading at or above point
and runs to the next heading of any level or to the end of the buffer."
  (save-excursion
    (end-of-line)
    (unless (re-search-backward "^\\*+ " nil t)
      (user-error "No heading above point; select the links as a region"))
    (list (line-beginning-position 2)
          (autoslip-roam--section-end))))

;;;###autoload
(defun autoslip-roam-reverse-link-list (beg end)
  "Reverse the order of the link lines between BEG and END.
Interactively, act on the active region.  Without an active region, act
on the body of the section that contains point, for example the whole
list under the Child Notes heading.

The region is widened to whole lines.  Only the non-blank lines trade
places.  Blank lines keep their positions, so a list with a blank line
between the links keeps that spacing."
  (interactive
   (if (use-region-p)
       (list (region-beginning) (region-end))
     (autoslip-roam--section-body-bounds)))
  (save-excursion
    (let* ((beg (progn (goto-char beg) (line-beginning-position)))
           (end (progn (goto-char end)
                       (if (and (bolp) (> (point) beg))
                           (1- (point))
                         (line-end-position))))
           (lines (split-string (buffer-substring-no-properties beg end) "\n"))
           (blank-p (lambda (line) (string-match-p "\\`[ \t]*\\'" line)))
           (entries (reverse (cl-remove-if blank-p lines)))
           (count (length entries))
           (new (mapconcat (lambda (line)
                             (if (funcall blank-p line) line (pop entries)))
                           lines "\n")))
      (when (< count 2)
        (user-error "Need at least two non-blank lines to reverse"))
      (atomic-change-group
        (goto-char beg)
        (delete-region beg end)
        (insert new))
      (message "Reversed %d lines" count))))

(defun autoslip-roam--insert-forward-link-properties (child-node parent-file)
  "Append CHILD-NODE's id to the children property in PARENT-FILE."
  (let ((child-id (org-roam-node-id child-node)))
    (with-current-buffer (find-file-noselect parent-file)
      (save-excursion
        (let* ((existing (autoslip-roam--children-property-ids))
               (merged (if (member child-id existing)
                           existing
                         (append existing (list child-id)))))
          (autoslip-roam--set-children-property-ids merged)))
      (save-buffer)
      (org-roam-db-update-file parent-file))))

(defun autoslip-roam--insert-forward-link (child-node parent-file)
  "Insert a forward link to CHILD-NODE in PARENT-FILE.
Dispatches on `autoslip-roam-link-storage'."
  (pcase autoslip-roam-link-storage
    ('properties (autoslip-roam--insert-forward-link-properties child-node parent-file))
    (_           (autoslip-roam--insert-forward-link-headings child-node parent-file))))

(defun autoslip-roam--update-forward-link (child-id old-title new-title file)
  "Show NEW-TITLE in the child link to CHILD-ID in FILE.
Only a link under `autoslip-roam-forward-link-heading' whose description
is OLD-TITLE is changed, so a description of your own is kept."
  (with-current-buffer (find-file-noselect file)
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (let ((case-fold-search nil)
              (heading autoslip-roam-forward-link-heading))
          (when (and (or (null heading)
                         (re-search-forward
                          (autoslip-roam--heading-regexp heading) nil t))
                     (search-forward
                      (autoslip-roam--format-link child-id old-title)
                      (and heading (autoslip-roam--section-end)) t))
            (replace-match (autoslip-roam--format-link child-id new-title)
                           t t)
            (save-buffer)
            (org-roam-db-update-file file)))))))

(defun autoslip-roam--insert-crosslink (_target-node source-node target-file)
  "Insert a reciprocal cross-link to SOURCE-NODE in TARGET-FILE.
SOURCE-NODE is the node that initiated the link."
  (let ((source-id (org-roam-node-id source-node)))
    (with-current-buffer (find-file-noselect target-file)
      (save-excursion
        (if autoslip-roam-crosslink-heading
            (progn
              (goto-char (point-min))
              (autoslip-roam--goto-or-create-heading
               autoslip-roam-crosslink-heading)
              (end-of-line)
              (insert "\n"))
          ;; No heading, insert at end of buffer
          (goto-char (point-max))
          (unless (bolp) (insert "\n"))
          (insert "\n"))
        ;; A link to the source anywhere in the file is enough.
        (unless (save-excursion
                  (goto-char (point-min))
                  (re-search-forward (concat "\\[\\[id:" source-id "\\]")
                                     nil t))
          (insert (autoslip-roam--format-link
                   source-id (org-roam-node-title source-node))
                  "\n")))
      (save-buffer)
      (org-roam-db-update-file target-file))))

;;; ============================================================================
;;; Linking a new note with its parent
;;; ============================================================================

(defun autoslip-roam--buffer-title ()
  "Return the value of the #+title keyword of the current buffer, or nil."
  (org-with-wide-buffer
   (goto-char (point-min))
   (let ((case-fold-search t))
     (when (re-search-forward "^#\\+title:[ \t]*\\(.*?\\)[ \t]*$" nil t)
       (let ((title (match-string-no-properties 1)))
         (unless (string-empty-p title) title))))))

(defun autoslip-roam--node-at-point-or-buffer ()
  "Return the org-roam node at point, with its title filled in.
`org-roam-capture-new-node-hook' runs before a new file is saved, so
the org-roam database does not know the note yet and
`org-roam-node-at-point' returns a node without a title.  In that case
build the node from the ID and the #+title keyword of the buffer."
  (let ((node (org-roam-node-at-point)))
    (if (and node (org-roam-node-title node))
        node
      (when-let* ((id (or (and node (org-roam-node-id node))
                          (org-entry-get (point-min) "ID")))
                  (title (autoslip-roam--buffer-title)))
        (org-roam-node-create
         :id id
         :title title
         :file (buffer-file-name (buffer-base-buffer)))))))

(defun autoslip-roam--link-child-and-parent (child-node parent-node)
  "Link CHILD-NODE and PARENT-NODE to each other and save both files.
The current buffer must visit the file of CHILD-NODE."
  (autoslip-roam--insert-backlink parent-node)
  (save-buffer)
  (when-let* ((child-file (org-roam-node-file child-node)))
    (org-roam-db-update-file child-file))
  ;; This also updates the database entry of the parent.
  (when-let* ((parent-file (org-roam-node-file parent-node)))
    (autoslip-roam--insert-forward-link child-node parent-file)))

(defun autoslip-roam--clear-pending-child ()
  "Forget the parent and the title stored for the capture hook."
  (setq autoslip-roam--pending-parent-node nil
        autoslip-roam--pending-child-title nil))

(defun autoslip-roam--process-new-node ()
  "Process newly created org-roam node for folgezettel backlinks.
This function is called after a new node is created.
Creates bidirectional links:
- A link to the parent under \"Parent Note\" in the child
- A link to the child under \"Child Notes\" in the parent"
  (when-let* ((current-node (autoslip-roam--node-at-point-or-buffer))
              (title (org-roam-node-title current-node))
              (folgezettel (autoslip-roam--extract-from-title title))
              (parent-addr (autoslip-roam--parse-address folgezettel)))
    ;; Use stored parent node if available and title matches, otherwise find it
    (let ((parent-node
           (if (and autoslip-roam--pending-parent-node
                    autoslip-roam--pending-child-title
                    (string= title autoslip-roam--pending-child-title))
               autoslip-roam--pending-parent-node
             (autoslip-roam--find-parent-node parent-addr))))
      (when parent-node
        (autoslip-roam--link-child-and-parent current-node parent-node)
        (message "Created bidirectional links between '%s' and parent '%s'"
                 title (org-roam-node-title parent-node)))
      (autoslip-roam--clear-pending-child))))

(defun autoslip-roam-add-backlink-to-parent ()
  "Manually add a backlink to the parent note based on folgezettel in title.
Also adds a forward link in the parent note.
Useful for existing notes or when automatic insertion fails."
  (interactive)
  ;; Sync database to ensure we have current data
  (autoslip-roam--maybe-sync-db)
  (let* ((node (org-roam-node-at-point))
         (title (and node (org-roam-node-title node)))
         (address (autoslip-roam--extract-from-title title))
         (parent-address (autoslip-roam--parse-address address))
         (parent (autoslip-roam--find-parent-node parent-address)))
    (cond
     ((not node)
      (message "No org-roam node found at point"))
     ((not title)
      (message "Current node has no title"))
     ((not address)
      (message "No folgezettel pattern found in title: %s" title))
     ((not parent-address)
      (message "Could not determine parent address for folgezettel: %s (this may be a root note with no parent)" address))
     ((not parent)
      (message "Could not find parent note with address '%s'. Make sure a note exists with this folgezettel in its title." parent-address))
     (t
      (autoslip-roam--link-child-and-parent node parent)
      (message "Inserted bidirectional links with parent note: %s"
               (org-roam-node-title parent))))))

;;; ============================================================================
;;; Repairing missing links
;;; ============================================================================

(defun autoslip-roam--file-has-backlink-p (parent-id)
  "Return non-nil when the current buffer records PARENT-ID as its parent.
The check follows `autoslip-roam-link-storage'."
  (pcase autoslip-roam-link-storage
    ('properties
     (equal (autoslip-roam--get-top-property autoslip-roam-parent-property)
            parent-id))
    (_ (autoslip-roam--link-under-heading-p
        parent-id autoslip-roam-backlink-heading))))

(defun autoslip-roam--file-has-forward-link-p (child-id)
  "Return non-nil when the current buffer records CHILD-ID as a child.
The check follows `autoslip-roam-link-storage'."
  (pcase autoslip-roam-link-storage
    ('properties
     (and (member child-id (autoslip-roam--children-property-ids)) t))
    (_ (autoslip-roam--link-under-heading-p
        child-id autoslip-roam-forward-link-heading))))

(defmacro autoslip-roam--with-file-text (file &rest body)
  "Run BODY in a buffer that holds the text of FILE.
The buffer that visits FILE is used when there is one, so that unsaved
changes are seen.  Otherwise the text is read into a temporary buffer."
  (declare (indent 1))
  (let ((buffer (make-symbol "buffer")))
    `(let ((,buffer (find-buffer-visiting ,file)))
       (if ,buffer
           (with-current-buffer ,buffer ,@body)
         (with-temp-buffer
           (insert-file-contents ,file)
           ,@body)))))

(defmacro autoslip-roam--editing-file (file &rest body)
  "Run BODY, then close FILE when BODY was what opened it."
  (declare (indent 1))
  (let ((was-open (make-symbol "was-open"))
        (buffer (make-symbol "buffer")))
    `(let ((,was-open (find-buffer-visiting ,file)))
       (prog1 (progn ,@body)
         (unless ,was-open
           (let ((,buffer (find-buffer-visiting ,file)))
             (when (and ,buffer (not (buffer-modified-p ,buffer)))
               (kill-buffer ,buffer))))))))

(defun autoslip-roam--title-begins-with-p (address node)
  "Return non-nil when the title of NODE begins with ADDRESS."
  (string-prefix-p address (string-trim-left (org-roam-node-title node))))

(defun autoslip-roam--address-table ()
  "Return a hash table that maps each folgezettel address to its node.
When an address is found in two titles, the title that begins with the
address wins.  Otherwise the first note wins."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (node (org-roam-node-list))
      (when-let* ((address (autoslip-roam--node-address node)))
        (let ((existing (gethash address table)))
          (when (or (null existing)
                    (and (autoslip-roam--title-begins-with-p address node)
                         (not (autoslip-roam--title-begins-with-p
                               address existing))))
            (puthash address node table)))))
    table))

(defun autoslip-roam--find-missing-links ()
  "Return the parent and child links that are missing in the vault.
Each element is a plist with the keys :child, :parent, :backlink, and
:forward.  :child and :parent are nodes.  :backlink is non-nil when the
child lacks its link to the parent.  :forward is non-nil when the
parent lacks its link to the child.  Notes whose parent does not exist
are not listed, because there is nothing to link them to."
  (let ((table (autoslip-roam--address-table))
        missing)
    (maphash
     (lambda (address child)
       (when-let* ((parent-address (autoslip-roam--parse-address address))
                   (parent (gethash parent-address table))
                   (child-file (org-roam-node-file child))
                   (parent-file (org-roam-node-file parent))
                   (child-id (org-roam-node-id child))
                   (parent-id (org-roam-node-id parent)))
         (when (and (file-readable-p child-file)
                    (file-readable-p parent-file))
           (let ((backlink (not (autoslip-roam--with-file-text child-file
                                  (autoslip-roam--file-has-backlink-p
                                   parent-id))))
                 (forward (not (autoslip-roam--with-file-text parent-file
                                 (autoslip-roam--file-has-forward-link-p
                                  child-id)))))
             (when (or backlink forward)
               (push (list :child child :parent parent
                           :backlink backlink :forward forward)
                     missing))))))
     table)
    (autoslip-roam--sort-by-address
     missing
     (lambda (item)
       (autoslip-roam--node-address (plist-get item :child))))))

(defun autoslip-roam--repair-one (item)
  "Add the links that ITEM says are missing.
ITEM is an element of the list from `autoslip-roam--find-missing-links'.
Return the number of links added."
  (let* ((child (plist-get item :child))
         (parent (plist-get item :parent))
         (child-file (org-roam-node-file child))
         (parent-file (org-roam-node-file parent))
         (added 0))
    (when (plist-get item :backlink)
      (autoslip-roam--editing-file child-file
        (with-current-buffer (find-file-noselect child-file)
          (autoslip-roam--insert-backlink parent)
          (save-buffer))
        (org-roam-db-update-file child-file))
      (setq added (1+ added)))
    (when (plist-get item :forward)
      (autoslip-roam--editing-file parent-file
        (autoslip-roam--insert-forward-link child parent-file))
      (setq added (1+ added)))
    added))

(defconst autoslip-roam--buffer-rule (concat (make-string 60 ?=) "\n")
  "Line below the first line of the tree, chain, and repair buffers.")

(defun autoslip-roam--repair-report (missing)
  "Show MISSING, a list of missing links, in a buffer and return the buffer."
  (let ((buffer (get-buffer-create "*Autoslip Repair*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "Autoslip link repair: %d notes with a missing link\n"
                        (length missing))
                autoslip-roam--buffer-rule
                "B: the note lacks its link to the parent.\n"
                "F: the parent lacks its link to the note.\n\n")
        (dolist (item missing)
          (insert (format "%s%s  %s\n      parent: %s\n"
                          (if (plist-get item :backlink) "B" "-")
                          (if (plist-get item :forward) "F" "-")
                          (org-roam-node-title (plist-get item :child))
                          (org-roam-node-title (plist-get item :parent))))))
      (goto-char (point-min))
      (special-mode))
    buffer))

;;;###autoload
(defun autoslip-roam-repair-links (&optional report-only no-confirm)
  "Find and add the parent and child links that are missing in the vault.
Every note with a folgezettel address is compared with its parent note.
A link that is already there is left alone, so the command is safe to
run more than once.

With REPORT-ONLY, a prefix argument when called interactively, list the
missing links in a buffer and change nothing.  Otherwise list them, ask
for confirmation, and add them.  A non-nil NO-CONFIRM skips the question
when the function is called from Lisp.

Return the number of links added, or the list of missing links with
REPORT-ONLY."
  (interactive "P")
  (autoslip-roam--maybe-sync-db)
  (let* ((missing (autoslip-roam--find-missing-links))
         (links (apply #'+ (mapcar (lambda (item)
                                     (+ (if (plist-get item :backlink) 1 0)
                                        (if (plist-get item :forward) 1 0)))
                                   missing))))
    (cond
     ((null missing)
      (message "No missing parent or child links were found.")
      (if report-only nil 0))
     (report-only
      (display-buffer (autoslip-roam--repair-report missing))
      (message "%d links are missing in %d notes.  Nothing was changed."
               links (length missing))
      missing)
     ((or no-confirm
          (progn
            (display-buffer (autoslip-roam--repair-report missing))
            (y-or-n-p (format "Add %d missing links for %d notes? "
                              links (length missing)))))
      (let ((added 0))
        (dolist (item missing)
          (setq added (+ added (autoslip-roam--repair-one item))))
        (message "Added %d links for %d notes." added (length missing))
        added))
     (t
      (message "Nothing was changed.")
      0))))

;;; ============================================================================
;;; Linking root notes to the index of indices
;;; ============================================================================

(defun autoslip-roam--root-title-p (title)
  "Return non-nil when TITLE is the title of a root note.
A root title begins with an integer and a period, as in \"1. Topic\"."
  (when-let* ((address (and title (autoslip-roam--extract-from-title title))))
    (and (autoslip-roam--root-address-p address)
         (string-prefix-p address (string-trim-left title)))))

(defun autoslip-roam--index-node ()
  "Return the note with the address `autoslip-roam-index-address', or nil."
  (gethash autoslip-roam-index-address (autoslip-roam--address-table)))

(defun autoslip-roam--add-index-backlink (root-node index-node)
  "Link ROOT-NODE back to INDEX-NODE.  Return non-nil when a link was added.
The link is stored the way a parent link is stored, and it is shown with
the title of the index note.  Nothing is changed when the link is there."
  (let ((file (org-roam-node-file root-node))
        (index-id (org-roam-node-id index-node)))
    (unless (autoslip-roam--with-file-text file
              (autoslip-roam--file-has-backlink-p index-id))
      (autoslip-roam--editing-file file
        (with-current-buffer (find-file-noselect file)
          (let ((autoslip-roam-parent-link-description nil))
            (autoslip-roam--insert-backlink index-node))
          (save-buffer))
        (org-roam-db-update-file file))
      t)))

;;;###autoload
(defun autoslip-roam-add-backlink-from-root-to-00-index (&optional all-roots)
  "Link the current root note back to the index of indices.
The index of indices is the note whose title carries the address in
`autoslip-roam-index-address', \"00.0\" by default.  The link is put
where a parent link goes, because a root note has no parent of its own.
A link that is already there is left alone.

With ALL-ROOTS, a prefix argument when called interactively, do this for
every root note in the vault.

Return the number of links added."
  (interactive "P")
  (autoslip-roam--maybe-sync-db)
  (let ((index (autoslip-roam--index-node)))
    (unless index
      (user-error "No note with the address %s was found.  %s"
                  autoslip-roam-index-address
                  "See `autoslip-roam-index-address'"))
    (if all-roots
        (let ((added 0)
              (roots 0))
          (dolist (node (org-roam-node-list))
            (when (and (autoslip-roam--root-title-p (org-roam-node-title node))
                       (org-roam-node-file node)
                       (file-readable-p (org-roam-node-file node)))
              (setq roots (1+ roots))
              (when (autoslip-roam--add-index-backlink node index)
                (setq added (1+ added)))))
          (message "Added the link to \"%s\" in %d of %d root notes."
                   (org-roam-node-title index) added roots)
          added)
      (let* ((node (org-roam-node-at-point))
             (title (and node (org-roam-node-title node))))
        (cond
         ((not (autoslip-roam--root-title-p title))
          (user-error "This note is not a root note: %s"
                      (or title "(no org-roam note at point)")))
         ((autoslip-roam--add-index-backlink node index)
          (message "Added the link to \"%s\"." (org-roam-node-title index))
          1)
         (t
          (message "The link to \"%s\" is already there."
                   (org-roam-node-title index))
          0))))))

;;; ============================================================================
;;; Validating addresses
;;; ============================================================================

(defun autoslip-roam--validate-no-multiple-periods (address)
  "Check that ADDRESS contains at most one period (after the root number).
Returns nil if valid, or an error message string if invalid."
  (when (and address (stringp address))
    (let ((period-count (length (seq-filter (lambda (c) (= c ?.)) address))))
      (when (> period-count 1)
        (format "Invalid address '%s': Only one period is allowed after the root number. Found %d periods."
                address period-count)))))

(defconst autoslip-roam--unsafe-filename-characters "/\\,!<>;&$*?{}`'\""
  "Characters that cause trouble in file names.
When an address holds several invalid characters, these are reported
first and in this order.")

(defun autoslip-roam--validate-no-invalid-characters (address)
  "Check that ADDRESS holds only digits, lowercase letters, and periods.
Returns nil if valid, or an error message string if invalid."
  (when (and address (stringp address))
    (let* ((case-fold-search nil)
           (invalid (string-to-list
                     (replace-regexp-in-string "[0-9a-z.]" "" address)))
           (unsafe (seq-filter
                    (lambda (char) (memq char invalid))
                    (string-to-list autoslip-roam--unsafe-filename-characters))))
      (when invalid
        (format "Invalid address '%s': Contains invalid character(s): %s. Only digits (0-9), lowercase letters (a-z), and a single period are allowed."
                address
                (mapconcat #'char-to-string
                           (seq-uniq (append unsafe invalid))
                           ", "))))))

(defun autoslip-roam--validate-alternation-pattern (address)
  "Check that number and letter segments alternate in ADDRESS.
After the initial number and optional .number, the pattern must alternate:
- Letter segments must follow number segments
- Number segments must follow letter segments
Extended alphabet sequences like \"aa\", \"ab\", and \"aaa\" are valid as
single letter segments.
Returns nil if valid, or an error message string if invalid."
  ;; NOTE: each segment below is a maximal run of letters or of digits, so
  ;; two neighbors never have the same type.  This check therefore accepts
  ;; every address; malformed ones are caught by the other validators.
  (when (and address (stringp address))
    ;; First, extract the part after the root (e.g., from "1.2abc3d" get "abc3d")
    (when (string-match "^[0-9]+\\(?:\\.[0-9]+\\)?\\(.*\\)$" address)
      (let ((suffix (match-string 1 address)))
        (when (> (length suffix) 0)
          ;; Parse the suffix into segments of contiguous letters or numbers
          (let ((segments '())
                (pos 0)
                (len (length suffix)))
            (while (< pos len)
              (cond
               ;; Letter sequence (including extended like aa, ab, aaa)
               ((string-match "\\`[a-z]+" (substring suffix pos))
                (let ((match (match-string 0 (substring suffix pos))))
                  (push (cons 'letters match) segments)
                  (setq pos (+ pos (length match)))))
               ;; Number sequence
               ((string-match "\\`[0-9]+" (substring suffix pos))
                (let ((match (match-string 0 (substring suffix pos))))
                  (push (cons 'numbers match) segments)
                  (setq pos (+ pos (length match)))))
               ;; Unexpected character (shouldn't happen if other validations pass)
               (t (setq pos len))))

            ;; Check alternation: letter segments and number segments should alternate
            ;; Valid: letters -> numbers -> letters -> numbers ...
            ;; Invalid: letters -> letters or numbers -> numbers
            (setq segments (reverse segments))
            (let ((prev-type nil)
                  (error-msg nil))
              (dolist (seg segments)
                (let ((seg-type (car seg))
                      (seg-value (cdr seg)))
                  (when (and prev-type (eq prev-type seg-type))
                    (setq error-msg
                          (if (eq seg-type 'numbers)
                              (format "Invalid address '%s': Number segment '%s' cannot directly follow another number segment. Use a letter between numeric segments (e.g., '1.2a3' not '1.23' for a child of '1.2')."
                                      address seg-value)
                            ;; This case shouldn't happen with proper parsing since
                            ;; consecutive letters are grouped together
                            (format "Invalid address '%s': Consecutive letter segments detected. This is an internal error."
                                    address))))
                  (setq prev-type seg-type)))
              error-msg)))))))

(defun autoslip-roam--digit-p (char)
  "Return non-nil if CHAR is a digit."
  (<= ?0 char ?9))

(defun autoslip-roam--letter-p (char)
  "Return non-nil if CHAR is a lowercase letter."
  (<= ?a char ?z))

(defun autoslip-roam--validate-child-for-parent (parent-address child-suffix)
  "Validate that CHILD-SUFFIX is appropriate for PARENT-ADDRESS.
Returns nil if valid, or an error message string if invalid.

Rules:
- If parent ends with a number, child must start with a letter OR be .number
- If parent ends with a letter, child must start with a number"
  (when (and (stringp parent-address) (stringp child-suffix)
             (not (string-empty-p parent-address))
             (not (string-empty-p child-suffix)))
    (let ((parent-end (aref parent-address (1- (length parent-address))))
          (child-start (aref child-suffix 0)))
      (cond
       ((and (autoslip-roam--digit-p parent-end)
             (autoslip-roam--digit-p child-start))
        (format "Invalid child suffix '%s' for parent '%s': Parent ends with a number, so child must start with a letter (e.g., '%sa') or use a dot for numeric children (e.g., '%s.1')."
                child-suffix parent-address parent-address parent-address))
       ((and (autoslip-roam--letter-p parent-end)
             (autoslip-roam--letter-p child-start))
        (format "Invalid child suffix '%s' for parent '%s': Parent ends with a letter, so child must start with a number (e.g., '%s1'). You cannot add a letter child to a letter-ending parent."
                child-suffix parent-address parent-address))))))

(defun autoslip-roam-validate-address (address)
  "Validate that ADDRESS follows proper folgezettel format.
Returns t if valid, nil otherwise.
Use `autoslip-roam-validate-address-full' for detailed error messages."
  (and address
       (stringp address)
       (not (autoslip-roam--validate-no-invalid-characters address))
       (not (autoslip-roam--validate-no-multiple-periods address))
       (not (autoslip-roam--validate-alternation-pattern address))
       (string-match-p "^[0-9]+\\(?:\\.[0-9]+\\)?\\(?:[a-z]+[0-9]*\\)*$" address)))

(defun autoslip-roam-validate-address-full (address)
  "Validate ADDRESS and return detailed error information.
Returns nil if valid, or a list of error message strings if invalid."
  (if (not (stringp address))
      (list "Address must be a non-empty string.")
    (delq nil
          (list
           (autoslip-roam--validate-no-invalid-characters address)
           (autoslip-roam--validate-no-multiple-periods address)
           (autoslip-roam--validate-alternation-pattern address)
           (unless (string-match-p "^[0-9]" address)
             (format "Invalid address '%s': Must start with a number."
                     address))))))

(defun autoslip-roam-validate-new-child (parent-address child-address)
  "Validate that CHILD-ADDRESS is a valid child of PARENT-ADDRESS.
Returns nil if valid, or a list of error message strings if invalid."
  (let ((parent-errors (autoslip-roam-validate-address-full parent-address))
        (child-errors (autoslip-roam-validate-address-full child-address)))
    (delq nil
          (if (or parent-errors child-errors)
              (list
               (when parent-errors
                 (format "Parent address errors: %s"
                         (string-join parent-errors "; ")))
               (when child-errors
                 (format "Child address errors: %s"
                         (string-join child-errors "; "))))
            ;; Both addresses are well formed, so check how they relate.
            (list
             (cond
              ((not (string-prefix-p parent-address child-address))
               (format "Child '%s' must start with parent address '%s'."
                       child-address parent-address))
              ((string= parent-address child-address)
               "Child address cannot be identical to parent address.")
              (t
               (autoslip-roam--validate-child-for-parent
                parent-address
                (substring child-address (length parent-address))))))))))

(defun autoslip-roam-report-validation-errors (address)
  "Interactively validate ADDRESS and display any errors.
Returns t if valid, nil if invalid."
  (interactive "sEnter folgezettel address to validate: ")
  (let ((errors (autoslip-roam-validate-address-full address)))
    (if errors
        (progn
          (message "Validation FAILED for '%s':\n%s"
                   address
                   (string-join errors "\n"))
          nil)
      (message "Validation PASSED: '%s' is a valid folgezettel address." address)
      t)))

;;; ============================================================================
;;; Suggesting and creating child notes
;;; ============================================================================

(defun autoslip-roam--next-letter-sequence (current)
  "Return the next letter sequence after CURRENT.
Examples: a -> b, z -> aa, az -> ba, zz -> aaa"
  (if (string-empty-p current)
      "a"
    (let ((head (substring current 0 -1))
          (last-char (aref current (1- (length current)))))
      (if (= last-char ?z)
          ;; Carry into the letter to the left, as when 19 becomes 20.
          (concat (autoslip-roam--next-letter-sequence head) "a")
        (concat head (string (1+ last-char)))))))

(defun autoslip-roam--later-letters-p (a b)
  "Return non-nil if the letters A come after the letters B as children.
The children run from \"a\" to \"z\" and go on with \"aa\", so a longer
string comes after every shorter one."
  (if (= (length a) (length b))
      (string> a b)
    (> (length a) (length b))))

(defun autoslip-roam-suggest-next-child (parent-address)
  "Suggest the next child address for PARENT-ADDRESS.
Returns a list of valid suggestions based on the parent's type.

Addressing rules:
- If parent is a root (e.g., \"7.\" or the legacy bare \"7\"):
  can ONLY add dot-number child (7.1)
- If parent has a dot with a subtopic (e.g., \"7.1\"):
  can ONLY add letter child (7.1a)
- If parent ends with a letter (e.g., \"7.1a\"):
  can ONLY add number child (7.1a1)

Returns nil with an error message if PARENT-ADDRESS is invalid."
  (if-let* ((errors (autoslip-roam-validate-address-full parent-address)))
      (progn
        (message "Cannot suggest children: %s" (string-join errors "; "))
        nil)
    (let* ((parent (autoslip-roam--canonicalize-root parent-address))
           ;; What each existing child adds to the parent: "2" or "b".
           (suffixes (mapcar (lambda (child)
                               (substring (autoslip-roam--node-address child)
                                          (length parent)))
                             (autoslip-roam--children-nodes-of parent))))
      (cond
       ;; A root ("7.") or a letter ("7.1a") is followed by a number.
       ((or (autoslip-roam--root-address-p parent)
            (string-match-p "[a-z]\\'" parent))
        (let ((highest (apply #'max 0 (mapcar #'string-to-number suffixes))))
          (list (concat parent (number-to-string (1+ highest))))))
       ;; A subtopic ("7.1") is followed by a letter, never a second dot.
       ((string-match-p "\\." parent)
        (let ((highest (car (sort suffixes
                                  #'autoslip-roam--later-letters-p))))
          (list (concat parent
                        (autoslip-roam--next-letter-sequence
                         (or highest ""))))))))))

(defun autoslip-roam--checked-child-address (parent-node address)
  "Return ADDRESS when a child of PARENT-NODE can take it.
A nil ADDRESS stands for the next free child address.  Signal a
`user-error' when the parent has no address, or when ADDRESS is not a
valid child address or is already in use."
  (let* ((parent-address (or (autoslip-roam--node-address parent-node)
                             (user-error
                              "Parent note has no folgezettel address in its title: %s"
                              (org-roam-node-title parent-node))))
         (address (or address
                      (car (autoslip-roam-suggest-next-child parent-address))
                      (user-error "Could not suggest a child address for '%s'"
                                  parent-address))))
    (when-let* ((errors (autoslip-roam-validate-new-child
                         parent-address address)))
      (user-error "Invalid child address '%s': %s"
                  address (string-join errors "; ")))
    (when-let* ((existing (autoslip-roam--index-exists-p address)))
      (user-error "Address '%s' is already used by \"%s\""
                  address (org-roam-node-title existing)))
    address))

(defun autoslip-roam-create-child (parent-node title &optional address immediate templates)
  "Create a child note of PARENT-NODE with TITLE and link the two notes.
This is the non-interactive core of `autoslip-roam-insert-next-child'.
Other packages can call it to create folgezettel notes from Lisp.

PARENT-NODE is an org-roam node whose title carries a folgezettel address.
TITLE is the title text without the address.  It may be nil or empty.
ADDRESS is the folgezettel address of the child.  When nil, the first
suggestion from `autoslip-roam-suggest-next-child' is used.
When IMMEDIATE is non-nil, the capture is finalized without showing the
capture buffer, and the first template in TEMPLATES is used.
TEMPLATES is a list of org-roam capture templates.  It defaults to
`org-roam-capture-templates'.

Signal a `user-error' when the parent has no address, when ADDRESS is not
a valid child of the parent, or when ADDRESS is already in use.

Return the new org-roam node when IMMEDIATE is non-nil and the node can
be found after the capture.  Otherwise return nil, because the capture
is still open."
  (let* ((address (autoslip-roam--checked-child-address parent-node address))
         (full-title (if (or (null title) (string-empty-p title))
                         address
                       (concat address " " title)))
         (node (org-roam-node-create :title full-title))
         (templates (or templates org-roam-capture-templates))
         (templates (if immediate
                        (list (append (car templates)
                                      '(:immediate-finish t)))
                      templates)))
    ;; Store parent node information for the capture hook
    (setq autoslip-roam--pending-parent-node parent-node
          autoslip-roam--pending-child-title full-title)
    (condition-case err
        (org-roam-capture- :node node :templates templates)
      ;; Do not leave a stale parent behind when the capture fails,
      ;; for example because of a malformed capture template.
      (error
       (autoslip-roam--clear-pending-child)
       (signal (car err) (cdr err))))
    (when immediate
      ;; The database may not know the new file yet, for example
      ;; when `org-roam-db-autosync-mode' is off.  Sync once if needed.
      (let ((id (org-roam-node-id node)))
        (or (and id (org-roam-node-from-id id))
            (progn (org-roam-db-sync)
                   (or (and id (org-roam-node-from-id id))
                       (autoslip-roam--index-exists-p address))))))))

(defun autoslip-roam-insert-next-child ()
  "Interactively create a new child note with suggested folgezettel.
Prompts for numeric or alphabetic suffix, validates the choice,
checks for duplicate indexes, prompts for a title, and creates the note.
Automatically creates bidirectional links between the new child and its parent:
- A link to the parent under \"Parent Note\" in the child
- A link to the child under \"Child Notes\" in the parent"
  (interactive)
  ;; Sync database to ensure we have current data
  (autoslip-roam--maybe-sync-db)
  (let* ((node (org-roam-node-at-point))
         (title (and node (org-roam-node-title node)))
         (address (autoslip-roam--extract-from-title title))
         (suggestions (and address
                           (autoslip-roam-suggest-next-child address))))
    (cond
     ((not address)
      (message "Current note does not have a valid folgezettel address in title: %s"
               (or title "(no node at point)")))
     ((not suggestions)
      (message "Could not generate suggestions for '%s'.
Check if it's a valid address." address))
     (t
      (let* ((choice (completing-read
                      (format "Choose next child address (parent: %s): " address)
                      suggestions
                      nil nil nil nil (car suggestions)))
             (errors (autoslip-roam-validate-new-child address choice)))
        (cond
         (errors
          (message "Invalid child address '%s':\n%s" choice (string-join errors "\n"))
          (when (y-or-n-p "Would you like to try again with a valid address? ")
            (autoslip-roam-insert-next-child)))
         ((not (autoslip-roam-check-duplicate-index choice))
          (when (y-or-n-p "Would you like to try again with a different address? ")
            (autoslip-roam-insert-next-child)))
         (t
          (autoslip-roam-create-child
           node
           (read-string (format "Enter title for %s: " choice))
           choice))))))))

;;; ============================================================================
;;; Reciprocal links after `org-insert-link'
;;; ============================================================================

(defun autoslip-roam--handle-crosslink-insertion (link &optional _description)
  "Create the reciprocal link after LINK was inserted in the current note.
This function is called via advice after `org-insert-link'."
  (when (and autoslip-roam-auto-crosslink
             (org-roam-node-at-point)
             link
             (string-match "^id:\\(.+\\)$" link))
    (let* ((target-id (match-string 1 link))
           (target-node (org-roam-node-from-id target-id))
           (source-node (org-roam-node-at-point)))
      (when (and target-node source-node
                 (not (string= (org-roam-node-id source-node)
                               (org-roam-node-id target-node))))
        (when-let* ((target-file (org-roam-node-file target-node)))
          (autoslip-roam--insert-crosslink target-node source-node target-file)
          (message "Created reciprocal link in: %s"
                   (org-roam-node-title target-node)))))))

(defun autoslip-roam--org-insert-link-advice (orig-fun &rest args)
  "Advice function to wrap `org-insert-link' for bidirectional linking.
ORIG-FUN is the original `org-insert-link' function.
ARGS are the arguments passed to `org-insert-link'."
  (let ((result (apply orig-fun args)))
    ;; After inserting link, check if it is an org-roam ID link
    (save-excursion
      (when (and (org-in-regexp org-link-bracket-re 1)
                 (match-string 1))
        (let ((link-data (match-string 1)))
          (when (string-match "^id:\\(.+\\)$" link-data)
            (autoslip-roam--handle-crosslink-insertion
             link-data
             (match-string 2))))))
    result))

;;; ============================================================================
;;; Navigation: goto-parent and list-children
;;; ============================================================================

(defun autoslip-roam--children-nodes-of (parent-address)
  "Return the list of org-roam nodes whose direct parent is PARENT-ADDRESS.
PARENT-ADDRESS may be in canonical form (\"1.\") or in the legacy bare
form (\"1\"); both resolve to the same set of children."
  (when parent-address
    (let ((canonical (autoslip-roam--canonicalize-root parent-address)))
      (seq-filter
       (lambda (node)
         (equal canonical
                (autoslip-roam--parse-address
                 (autoslip-roam--node-address node))))
       (org-roam-node-list)))))

(defun autoslip-roam--address-depth (address)
  "Return the hierarchical depth of ADDRESS.
A root (\"1.\" or the legacy bare \"1\") has depth 0; every extra segment adds one."
  (let ((depth 0)
        (cur address))
    (while (setq cur (autoslip-roam--parse-address cur))
      (setq depth (1+ depth)))
    depth))

(defun autoslip-roam--address-tokens (address)
  "Split ADDRESS into a list of comparable tokens.
Each token is either a number (an integer) or a letter sequence (a string).
A dot-number segment is represented as the same integer token as a bare
number; the shape of the address is already known from context.
Trailing periods on roots are absorbed because dots never appear in tokens.

Examples:
  \"1.\"        -> (1)
  \"1\"         -> (1)
  \"1.13\"      -> (1 13)
  \"1.13a\"     -> (1 13 \"a\")
  \"1.2a3b\"    -> (1 2 \"a\" 3 \"b\")"
  (let ((case-fold-search nil)
        (tokens '())
        (pos 0))
    (while (and (< pos (length address))
                (string-match "\\([0-9]+\\)\\|[a-z]+" address pos))
      (push (if (match-beginning 1)
                (string-to-number (match-string 0 address))
              (match-string 0 address))
            tokens)
      (setq pos (match-end 0)))
    (nreverse tokens)))

(defun autoslip-roam--compare-addresses (a b)
  "Return non-nil if address A sorts before address B in hierarchical order."
  (let ((a-rest (autoslip-roam--address-tokens a))
        (b-rest (autoslip-roam--address-tokens b)))
    ;; Drop the shared beginning.  The first difference decides.
    (while (and a-rest b-rest (equal (car a-rest) (car b-rest)))
      (pop a-rest)
      (pop b-rest))
    (let ((x (car a-rest))
          (y (car b-rest)))
      (cond
       ;; One address is the start of the other: the ancestor comes first.
       ((or (null x) (null y)) (and (null x) y t))
       ((and (numberp x) (numberp y)) (< x y))
       ((and (stringp x) (stringp y)) (string< x y))
       ;; Numbers come before letters.
       (t (numberp x))))))

(defun autoslip-roam--sort-by-address (items address-fn)
  "Sort ITEMS in hierarchical order of the address ADDRESS-FN returns."
  (sort items
        (lambda (a b)
          (autoslip-roam--compare-addresses (funcall address-fn a)
                                            (funcall address-fn b)))))

(defun autoslip-roam--addressed-node-at-point ()
  "Return the org-roam node at point.
Signal a `user-error' when there is none or when its title carries no
folgezettel address."
  (let ((node (or (org-roam-node-at-point)
                  (user-error "No org-roam node at point"))))
    (unless (autoslip-roam--node-address node)
      (user-error "Current note has no folgezettel address in its title"))
    node))

(defun autoslip-roam-goto-parent ()
  "Jump to the parent note of the current folgezettel-indexed note."
  (interactive)
  (autoslip-roam--maybe-sync-db)
  (let* ((address (autoslip-roam--node-address
                   (autoslip-roam--addressed-node-at-point)))
         (parent-address
          (or (autoslip-roam--parse-address address)
              (user-error "Note %s is a root note and has no parent"
                          address))))
    (org-roam-node-visit
     (or (autoslip-roam--find-parent-node parent-address)
         (user-error "No note found for parent address %s"
                     parent-address)))))

(defun autoslip-roam-list-children ()
  "Prompt for one of the current note's direct children and jump to it."
  (interactive)
  (autoslip-roam--maybe-sync-db)
  (let* ((address (or (autoslip-roam--node-address (org-roam-node-at-point))
                      (user-error
                       "Current note has no folgezettel address in its title")))
         (children (autoslip-roam--sort-by-address
                    (autoslip-roam--children-nodes-of address)
                    #'autoslip-roam--node-address)))
    (if (null children)
        (message "%s has no children" address)
      (let* ((titles (mapcar #'org-roam-node-title children))
             (choice (completing-read (format "Children of %s: " address)
                                      titles nil t)))
        (org-roam-node-visit
         (nth (seq-position titles choice) children))))))

;;; ============================================================================
;;; Tree visualization buffer
;;; ============================================================================

(defun autoslip-roam--insert-node-button (label depth id)
  "Insert a line with a button that visits the node ID.
LABEL is the text of the button and DEPTH its level of indentation.  The
line also carries ID as a text property, which the RET key reads."
  (let ((line-start (point)))
    (insert (make-string (* 2 depth) ?\s))
    (insert-text-button
     label
     'follow-link t
     'action (lambda (_)
               (when-let* ((node (org-roam-node-from-id id)))
                 (org-roam-node-visit node))))
    (insert "\n")
    (put-text-property line-start (point) 'folgezettel-node-id id)))

(defun autoslip-roam--visit-node-on-line (no-node-text gone-text)
  "Visit the node whose ID is stored on the current line.
Show NO-NODE-TEXT when the line has no ID.  GONE-TEXT is a format string
that is shown with the ID when the node no longer exists."
  (let* ((id (get-text-property (line-beginning-position)
                                'folgezettel-node-id))
         (node (and id (org-roam-node-from-id id))))
    (cond
     (node (org-roam-node-visit node))
     (id (message gone-text id))
     (t (message "%s" no-node-text)))))

(defvar autoslip-roam-tree-buffer-name "*Autoslip Tree*"
  "Buffer name used by `autoslip-roam-show-tree'.")

(defvar autoslip-roam-tree-mode-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "RET") #'autoslip-roam-tree-visit)
    (define-key m (kbd "q")   #'quit-window)
    (define-key m (kbd "g")   #'autoslip-roam-show-tree)
    (define-key m (kbd "n")   #'next-line)
    (define-key m (kbd "p")   #'previous-line)
    m)
  "Keymap for `autoslip-roam-tree-mode'.")

(define-derived-mode autoslip-roam-tree-mode special-mode
  "Autoslip-Tree"
  "Major mode for the folgezettel tree buffer.
\\{autoslip-roam-tree-mode-map}")

(defun autoslip-roam-tree-visit ()
  "Visit the org-roam node whose tree line is at point."
  (interactive)
  (autoslip-roam--visit-node-on-line
   "No node on this line"
   "Node %s no longer exists; press g to refresh"))

(defun autoslip-roam--tree-collect ()
  "Collect (ADDRESS . NODE) pairs for every node carrying a folgezettel."
  (let (pairs)
    (dolist (node (org-roam-node-list))
      (when-let* ((address (autoslip-roam--node-address node)))
        (push (cons address node) pairs)))
    pairs))

;;;###autoload
(defun autoslip-roam-show-tree ()
  "Display a hierarchical tree of all folgezettel-indexed org-roam notes.
Each line is a button; press RET (or click) to visit the note.
Press g to refresh, q to close."
  (interactive)
  (autoslip-roam--maybe-sync-db)
  (let ((pairs (autoslip-roam--sort-by-address
                (autoslip-roam--tree-collect) #'car))
        (buffer (get-buffer-create autoslip-roam-tree-buffer-name)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (autoslip-roam-tree-mode)
        (insert "Autoslip Tree\n"
                autoslip-roam--buffer-rule
                "RET: visit node   g: refresh   q: quit   n/p: move\n\n")
        (if (null pairs)
            (insert "No folgezettel-indexed notes found.\n")
          (pcase-dolist (`(,address . ,node) pairs)
            (autoslip-roam--insert-node-button
             (org-roam-node-title node)
             (autoslip-roam--address-depth address)
             (org-roam-node-id node)))))
      (goto-char (point-min)))
    (switch-to-buffer-other-window buffer)))

;;; ============================================================================
;;; Chain of thought (ancestor walk) and cross-linked chains
;;; ============================================================================

(defvar autoslip-roam-chain-buffer-name "*Autoslip Chain of Thought*"
  "Buffer name used by `autoslip-roam-show-chain-of-thought'.")

(defvar autoslip-roam-crosslinked-chains-buffer-name
  "*Autoslip Cross-linked Chains*"
  "Buffer name used by `autoslip-roam-show-crosslinked-chains'.")

(defvar-local autoslip-roam--chain-data nil
  "Buffer-local cache of the chain currently rendered in this buffer.
Value is a list of (ADDRESS TITLE ID) triples in root-to-leaf order.
ID may be nil for ancestors that have no note in the vault.")

(defvar-local autoslip-roam--chain-source-buffer nil
  "The note buffer that requested the current chain-of-thought view.")

(defvar-local autoslip-roam--chain-crosslinks nil
  "Buffer-local cache of cross-linked chains.
Value is a list of chains, each a list of (ADDRESS TITLE ID) triples
in root-to-leaf order.  Used by the cross-linked chains buffer.")

(defvar-local autoslip-roam--chain-show-function nil
  "The command that renders this view when called in the source note.")

(defun autoslip-roam--ancestor-addresses (address)
  "Return the chain of folgezettel addresses from root to ADDRESS (inclusive).
For example, (\"1.2a3\") expands to (\"1.\" \"1.2\" \"1.2a\" \"1.2a3\").
The root is reported in canonical form with a trailing period.
Returns nil when ADDRESS itself is nil or empty."
  (when (and address (stringp address) (not (string-empty-p address)))
    (let ((chain (list address))
          (cur address)
          (parent nil))
      (while (setq parent (autoslip-roam--parse-address cur))
        (push parent chain)
        (setq cur parent))
      chain)))

(defun autoslip-roam--chain-triples (address)
  "Return (ADDR TITLE ID) triples from root to ADDRESS.
Each entry in the returned list corresponds to one step of the chain.
TITLE and ID are taken from the org-roam node for that address if a
note exists; otherwise TITLE is the address itself and ID is nil."
  (mapcar (lambda (addr)
            (if-let* ((node (autoslip-roam--find-node addr)))
                (list addr (org-roam-node-title node) (org-roam-node-id node))
              (list addr addr nil)))
          (autoslip-roam--ancestor-addresses address)))

(defun autoslip-roam--insert-chain-as-org-list (chain)
  "Insert CHAIN, a list of (ADDR TITLE ID), as an indented org list."
  (let ((depth 0))
    (pcase-dolist (`(,_address ,title ,id) chain)
      (insert (make-string (* 2 depth) ?\s)
              "- "
              (if id
                  (autoslip-roam--format-link id title)
                (format "%s (no note)" title))
              "\n")
      (setq depth (1+ depth)))))

(defun autoslip-roam--chain-as-org-list (chain &optional heading)
  "Render CHAIN (root-to-leaf list of (ADDR TITLE ID)) as `org-mode' text.
When HEADING is non-nil, prepend a second-level org heading line."
  (with-temp-buffer
    (when (and heading (not (string-empty-p heading)))
      (insert "** " heading "\n"))
    (autoslip-roam--insert-chain-as-org-list chain)
    (buffer-string)))

(defvar autoslip-roam-chain-mode-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "RET") #'autoslip-roam-chain-visit)
    (define-key m (kbd "i")   #'autoslip-roam-chain-insert-into-source)
    (define-key m (kbd "q")   #'quit-window)
    (define-key m (kbd "g")   #'autoslip-roam-chain-refresh)
    (define-key m (kbd "n")   #'next-line)
    (define-key m (kbd "p")   #'previous-line)
    m)
  "Keymap for `autoslip-roam-chain-mode'.")

(define-derived-mode autoslip-roam-chain-mode special-mode
  "Autoslip-Chain"
  "Major mode for the chain-of-thought buffer.
\\{autoslip-roam-chain-mode-map}")

(defun autoslip-roam-chain-visit ()
  "Visit the org-roam node whose chain line is at point."
  (interactive)
  (autoslip-roam--visit-node-on-line
   "No note on this line"
   "Node %s no longer exists"))

(defun autoslip-roam-chain-refresh ()
  "Refresh the current chain view from its source note."
  (interactive)
  ;; Both variables are local to this view, so read them before
  ;; switching to the source note.
  (let ((source autoslip-roam--chain-source-buffer)
        (show autoslip-roam--chain-show-function))
    (if (not (buffer-live-p source))
        (message "Source buffer is no longer available")
      (with-current-buffer source
        (funcall show)))))

(defun autoslip-roam-chain-insert-into-source ()
  "Insert the chain rendered in this buffer into the source note."
  (interactive)
  (cond
   ((not (buffer-live-p autoslip-roam--chain-source-buffer))
    (user-error "Source buffer is no longer available"))
   (autoslip-roam--chain-crosslinks
    (let ((chains autoslip-roam--chain-crosslinks)
          (source autoslip-roam--chain-source-buffer))
      (with-current-buffer source
        (autoslip-roam--insert-crosslinked-chains-at-point chains)
        (save-buffer))
      (message "Inserted %d cross-linked chain(s) into %s"
               (length chains) (buffer-name source))))
   (autoslip-roam--chain-data
    (let ((chain autoslip-roam--chain-data)
          (source autoslip-roam--chain-source-buffer))
      (with-current-buffer source
        (autoslip-roam--insert-chain-at-point chain)
        (save-buffer))
      (message "Inserted chain-of-thought into %s" (buffer-name source))))
   (t (user-error "No chain data in this buffer"))))

(defun autoslip-roam--insert-chain-at-point (chain)
  "Insert CHAIN (list of (ADDR TITLE ID)) as an org outline at point.
Uses `autoslip-roam-chain-heading' when non-nil."
  (unless (bolp) (insert "\n"))
  (insert (autoslip-roam--chain-as-org-list
           chain autoslip-roam-chain-heading)))

(defun autoslip-roam--insert-crosslinked-chains-at-point (chains)
  "Insert each chain in CHAINS as a successive org outline at point."
  (unless (bolp) (insert "\n"))
  (when autoslip-roam-chain-crosslink-heading
    (insert "** " autoslip-roam-chain-crosslink-heading "\n"))
  (dolist (chain chains)
    (autoslip-roam--insert-chain-as-org-list chain)
    (insert "\n")))

(defun autoslip-roam--insert-chain-buttons (chain)
  "Insert one indented line for each (ADDR TITLE ID) in CHAIN.
The lines of existing notes are buttons that visit the note."
  (let ((depth 0))
    (pcase-dolist (`(,address ,title ,id) chain)
      (if id
          (autoslip-roam--insert-node-button
           (format "%s %s" address title) depth id)
        (insert (make-string (* 2 depth) ?\s)
                (format "%s  (no note in vault)\n" address)))
      (setq depth (1+ depth)))))

(defun autoslip-roam--render-chain-view (buffer source header insert-body)
  "Fill BUFFER, a view on the chains of the note in the buffer SOURCE.
HEADER is the text above the chains.  INSERT-BODY is a function without
arguments that stores the chain data in BUFFER and inserts the chains.
SOURCE is remembered so that the \"i\" key can insert back into it."
  (with-current-buffer buffer
    (let ((inhibit-read-only t))
      (erase-buffer)
      ;; The mode also clears the buffer-local chain data of the last view.
      (autoslip-roam-chain-mode)
      (setq autoslip-roam--chain-source-buffer source)
      (insert header)
      (funcall insert-body)
      (goto-char (point-min)))))

(defun autoslip-roam--render-chain-buffer (buffer header chain source-buffer)
  "Fill BUFFER with HEADER and the CHAIN of the note in SOURCE-BUFFER."
  (autoslip-roam--render-chain-view
   buffer source-buffer
   (concat header
           autoslip-roam--buffer-rule
           "RET: visit   i: insert into source   g: refresh   q: quit\n\n")
   (lambda ()
     (setq autoslip-roam--chain-data chain
           autoslip-roam--chain-show-function
           #'autoslip-roam-show-chain-of-thought)
     (autoslip-roam--insert-chain-buttons chain))))

;;;###autoload
(defun autoslip-roam-show-chain-of-thought ()
  "Show the folgezettel chain of thought for the current note.
The chain walks from the current note up through every ancestor to the
root of its folgezettel tree, showing only the connecting notes (not
the whole subtree).  Press \"i\" in the resulting buffer to insert the
chain into the current note."
  (interactive)
  (autoslip-roam--maybe-sync-db)
  (let* ((node (autoslip-roam--addressed-node-at-point))
         (address (autoslip-roam--node-address node))
         (source (current-buffer))
         (buffer (get-buffer-create autoslip-roam-chain-buffer-name)))
    (autoslip-roam--render-chain-buffer
     buffer
     (format "Chain of Thought: %s %s\n" address (org-roam-node-title node))
     (autoslip-roam--chain-triples address)
     source)
    (switch-to-buffer-other-window buffer)))

;;;###autoload
(defun autoslip-roam-insert-chain-of-thought ()
  "Insert the current note's chain of thought at point as an org outline.
Walks from the current note to the root of its folgezettel tree and
inserts one bullet per ancestor, each linking to the corresponding
org-roam node.  Honors `autoslip-roam-chain-heading'."
  (interactive)
  (autoslip-roam--maybe-sync-db)
  (let ((chain (autoslip-roam--chain-triples
                (autoslip-roam--node-address
                 (autoslip-roam--addressed-node-at-point)))))
    (autoslip-roam--insert-chain-at-point chain)
    (message "Inserted chain of thought (%d note%s)"
             (length chain) (if (= 1 (length chain)) "" "s"))))

(defun autoslip-roam--crosslink-ids-in-buffer ()
  "Return a list of org-roam node IDs linked under the Cross References heading.
Parses the current buffer for links of the form [[id:UUID][...]] that
appear between `autoslip-roam-crosslink-heading' and the next
heading at the same or shallower level.  Returns them in document order."
  (let (ids)
    (when autoslip-roam-crosslink-heading
      (save-excursion
        (goto-char (point-min))
        (when (re-search-forward
               (concat "^\\(\\*+\\) "
                       (regexp-quote autoslip-roam-crosslink-heading)
                       "[ \t]*$")
               nil t)
          (let ((section-end (autoslip-roam--section-end
                              (length (match-string 1)))))
            (while (re-search-forward "\\[\\[id:\\([^]]+\\)\\]" section-end t)
              (push (match-string-no-properties 1) ids))))))
    ;; IDS is in reverse document order; reverse once to restore order,
    ;; then drop duplicates keeping the first occurrence.
    (delete-dups (nreverse ids))))

(defun autoslip-roam--node-chain-triples (node)
  "Return the chain triples for NODE, or nil if NODE has no folgezettel."
  (when-let* ((address (autoslip-roam--node-address node)))
    (autoslip-roam--chain-triples address)))

(defun autoslip-roam--render-crosslinked-chains-buffer
    (buffer header chains source-buffer)
  "Fill BUFFER with HEADER and the CHAINS of the note in SOURCE-BUFFER."
  (autoslip-roam--render-chain-view
   buffer source-buffer
   (concat header
           autoslip-roam--buffer-rule
           "RET: visit   i: insert all into source   g: refresh   q: quit\n\n")
   (lambda ()
     (setq autoslip-roam--chain-crosslinks chains
           autoslip-roam--chain-show-function
           #'autoslip-roam-show-crosslinked-chains)
     (if (null chains)
         (insert "No cross-linked notes with folgezettel addresses found.\n")
       (dolist (chain chains)
         (pcase-let ((`(,address ,title ,_id) (car (last chain))))
           (insert (format "-- %s %s --\n" address title)))
         (autoslip-roam--insert-chain-buttons chain)
         (insert "\n"))))))

;;;###autoload
(defun autoslip-roam-show-crosslinked-chains ()
  "Show chains of thought for every cross-link in the current note.
Finds the IDs listed under `autoslip-roam-crosslink-heading' in
the current note and, for each one, walks that note's folgezettel
chain from root to leaf.  The result groups one chain per cross-linked
note in a dedicated buffer.  Press \"i\" to insert all chains into the
current note."
  (interactive)
  (autoslip-roam--maybe-sync-db)
  (let* ((source (current-buffer))
         (ids    (autoslip-roam--crosslink-ids-in-buffer))
         (chains (delq nil
                       (mapcar
                        (lambda (id)
                          (autoslip-roam--node-chain-triples
                           (org-roam-node-from-id id)))
                        ids)))
         (node   (org-roam-node-at-point))
         (title  (and node (org-roam-node-title node)))
         (buffer (get-buffer-create
                  autoslip-roam-crosslinked-chains-buffer-name))
         (header (format "Cross-linked Chains of Thought from: %s\n"
                         (or title (buffer-name source)))))
    (autoslip-roam--render-crosslinked-chains-buffer
     buffer header chains source)
    (switch-to-buffer-other-window buffer)))

;;; ============================================================================
;;; Reparent commands
;;; ============================================================================

(defun autoslip-roam--replace-title-keyword (new-title)
  "Replace the #+TITLE keyword in the current buffer with NEW-TITLE.
Returns non-nil if a title was found and replaced."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "^#\\+[Tt][Ii][Tt][Ll][Ee]:[ \t]*.*$" nil t)
      (replace-match (format "#+title: %s" new-title) t t)
      t)))

(defun autoslip-roam--remove-backlink-heading ()
  "Remove the Parent Note heading (and the link below it) from current buffer."
  (when autoslip-roam-backlink-heading
    (save-excursion
      (goto-char (point-min))
      (when (re-search-forward
             (concat "^\\(\\*+\\) "
                     (regexp-quote autoslip-roam-backlink-heading)
                     "[ \t]*$")
             nil t)
        (delete-region (match-beginning 0)
                       (autoslip-roam--section-end
                        (length (match-string 1))))))))

(defun autoslip-roam--remove-backlink ()
  "Remove the link to the parent from the current buffer.
Dispatches on `autoslip-roam-link-storage'."
  (pcase autoslip-roam-link-storage
    ('properties
     (autoslip-roam--delete-top-property autoslip-roam-parent-property))
    (_ (autoslip-roam--remove-backlink-heading))))

(defun autoslip-roam--remove-forward-link-line (child-id)
  "In the current buffer, remove any Child Notes line linking to CHILD-ID."
  (save-excursion
    (goto-char (point-min))
    (let ((pattern (format "^\\s-*\\[\\[id:%s\\].*\n"
                           (regexp-quote child-id))))
      (while (re-search-forward pattern nil t)
        (replace-match "")))))

(defun autoslip-roam--remove-forward-link (child-id)
  "Remove the link to the child CHILD-ID from the current buffer.
Dispatches on `autoslip-roam-link-storage'."
  (pcase autoslip-roam-link-storage
    ('properties
     (autoslip-roam--set-children-property-ids
      (remove child-id (autoslip-roam--children-property-ids))))
    (_ (autoslip-roam--remove-forward-link-line child-id))))

(defun autoslip-roam--rename-root-slug (base old-addr new-addr)
  "Return the file name BASE of a root with OLD-ADDR replaced by NEW-ADDR.
A slug drops the period of a root, so \"1. Topic\" is in \"1_topic.org\".
A lone number is common in file names.  It counts as the address only at
the start of BASE or after a timestamp of eight or more digits.
Return nil when the address is not there."
  (when (and (autoslip-roam--root-address-p old-addr)
             (string-match (concat "\\`\\(\\(?:[0-9]\\{8,\\}[-_]\\)?\\)"
                                   (string-remove-suffix "." old-addr)
                                   "\\([^0-9a-z]\\)")
                           base))
    (let* ((prefix (match-string 1 base))
           (next (match-string 2 base))
           (rest (substring base (match-beginning 2)))
           ;; Write "3.1" in the style of the rest of the file name.
           (separator (if (member next '("_" "-")) next ".")))
      (concat prefix
              (replace-regexp-in-string
               "\\." separator (string-remove-suffix "." new-addr) t t)
              rest))))

(defun autoslip-roam--compute-renamed-file (file old-addr new-addr)
  "Return a renamed FILE with OLD-ADDR replaced by NEW-ADDR in its basename.
Tries the literal form first, then the common org-roam slug variants
where \".\" is rendered as \"_\" or \"-\", and last the slug of a root,
which has no period at all.  Returns nil if no form of
OLD-ADDR is present, or if the rename would not change the basename."
  (when (and file (stringp file) old-addr new-addr
             (not (string-empty-p old-addr)))
    (let* ((base (file-name-nondirectory file))
           (new-base
            (or
             (seq-some
              (lambda (separator)
                (let ((old (replace-regexp-in-string "\\." separator old-addr t t))
                      ;; In a slug the final period of a root is dropped.
                      (new (replace-regexp-in-string
                            "\\." separator
                            (if (string= separator ".")
                                new-addr
                              (string-remove-suffix "." new-addr))
                            t t)))
                  (when (string-match (concat "\\(^\\|[^0-9a-z]\\)"
                                              (regexp-quote old)
                                              "\\([^0-9a-z]\\|$\\)")
                                      base)
                    (replace-match
                     (concat (match-string 1 base) new (match-string 2 base))
                     t t base))))
              '("." "_" "-"))
             (autoslip-roam--rename-root-slug base old-addr new-addr))))
      (when (and new-base (not (string= new-base base)))
        (expand-file-name new-base (file-name-directory file))))))

(defun autoslip-roam--rename-visited-file-to (new-file)
  "Rename the current visited file on disk to NEW-FILE and update the buffer."
  (let ((old-file (buffer-file-name)))
    (when (and old-file new-file
               (not (string= old-file new-file)))
      (when (file-exists-p new-file)
        (user-error "Cannot rename %s: target %s already exists"
                    old-file new-file))
      (rename-file old-file new-file t)
      (set-visited-file-name new-file nil t)
      (set-buffer-modified-p nil))))

(defun autoslip-roam--retitle (title old-addr new-addr)
  "Return TITLE with the address OLD-ADDR at its start replaced by NEW-ADDR.
A root may be written without its period, as in \"1 Topic\" for \"1.\".
A TITLE that does not start with OLD-ADDR is returned unchanged."
  (cond
   ((null title) nil)
   ((string-prefix-p old-addr title)
    (concat new-addr (substring title (length old-addr))))
   ((and (autoslip-roam--root-address-p old-addr)
         (equal old-addr (autoslip-roam--extract-from-title title)))
    (replace-regexp-in-string "\\`[0-9]+" new-addr title t t))
   (t title)))

(defun autoslip-roam--letters-to-number (letters)
  "Return the position of LETTERS in the sequence a, b, ..., z, aa, ab."
  (seq-reduce (lambda (number letter) (+ (* 26 number) (- letter ?a) 1))
              letters 0))

(defun autoslip-roam--number-to-letters (number)
  "Return the letters at position NUMBER in the sequence a, b, ..., z, aa."
  (when (< number 1)
    (user-error "Cannot reparent subtree: the child number %d has no letter"
                number))
  (let ((letters ""))
    (while (> number 0)
      (setq number (1- number)
            letters (concat (string (+ ?a (% number 26))) letters)
            number (/ number 26)))
    letters))

(defun autoslip-roam--rebase-descendant (address old-addr new-addr)
  "Return the address of the descendant ADDRESS after its ancestor moves.
The ancestor moves from OLD-ADDR to NEW-ADDR.

Numbers and letters alternate in an address: a root or a letter is
followed by a number, and any other number by a letter.  If NEW-ADDR
needs the other kind of child than OLD-ADDR, every part below it changes
its kind and keeps its position: 1 and \"a\" are both the first child.

Examples:
  1.2a3 from 1.2 to 2.7 -> 2.7a3
  1.2a3 from 1.2 to 4.  -> 4.1c
  1.2a3 from 1. to 3.1  -> 3.1b1c"
  (let* ((rest (substring address (length old-addr)))
         (last-char (aref new-addr (1- (length new-addr))))
         (needs-letters (autoslip-roam--digit-p last-char))
         (has-letters (autoslip-roam--letter-p (aref rest 0))))
    (concat new-addr
            (if (eq needs-letters has-letters)
                rest
              (mapconcat (lambda (token)
                           (if (numberp token)
                               (autoslip-roam--number-to-letters token)
                             (number-to-string
                              (autoslip-roam--letters-to-number token))))
                         (autoslip-roam--address-tokens rest)
                         "")))))

(defun autoslip-roam--parent-of-address (address)
  "Return the node of the parent of ADDRESS, or nil when there is none."
  (autoslip-roam--find-parent-node (autoslip-roam--parse-address address)))

(defun autoslip-roam--apply-reparent-to-node (node old-addr new-addr
                                                   &optional update-parent-links)
  "Rewrite NODE from OLD-ADDR to NEW-ADDR.
When UPDATE-PARENT-LINKS is non-nil, also refresh the Parent Note entry
so it points at the new parent node (if any).  Returns the new file path."
  (let* ((file (org-roam-node-file node))
         (old-title (org-roam-node-title node))
         (new-title (autoslip-roam--retitle old-title old-addr new-addr))
         (new-file (and autoslip-roam-rename-files-on-reparent
                        (autoslip-roam--compute-renamed-file
                         file old-addr new-addr))))
    (with-current-buffer (find-file-noselect file)
      (autoslip-roam--replace-title-keyword new-title)
      (when update-parent-links
        (autoslip-roam--remove-backlink)
        (when-let* ((new-parent (autoslip-roam--parent-of-address new-addr)))
          (autoslip-roam--insert-backlink new-parent)))
      ;; Persist the title/backlink edits BEFORE renaming: the rename helper
      ;; clears the buffer-modified flag (via set-visited-file-name +
      ;; set-buffer-modified-p nil), so a save-buffer placed after it is a
      ;; no-op and the new title never reaches disk.
      (save-buffer)
      (when new-file
        (autoslip-roam--rename-visited-file-to new-file)
        ;; Forget the old file name.  Otherwise the next sync removes the
        ;; note, because a file that the database knows is gone.
        (org-roam-db-clear-file file))
      (org-roam-db-update-file (buffer-file-name)))
    (or new-file file)))

(defun autoslip-roam--descendants-of (addr)
  "Return the list of (FZ . NODE) pairs that are descendants of ADDR.
The head note itself is not included.  Results are sorted so that
shallower nodes come before their own descendants."
  (autoslip-roam--sort-by-address
   (seq-filter (lambda (pair)
                 (autoslip-roam--ancestor-p addr (car pair)))
               (autoslip-roam--tree-collect))
   #'car))

(defun autoslip-roam--check-new-address (old-addr new-addr)
  "Signal a `user-error' unless a note can move from OLD-ADDR to NEW-ADDR.
Whether NEW-ADDR is already in use is not checked here."
  (when-let* ((errors (autoslip-roam-validate-address-full new-addr)))
    (user-error "Invalid new address: %s" (string-join errors "; ")))
  (when (string= old-addr new-addr)
    (user-error "New address is identical to the current one")))

(defun autoslip-roam--plan-subtree-moves (node old-addr new-addr)
  "Return the moves of the descendants of NODE as (OLD NEW NODE) lists.
OLD-ADDR and NEW-ADDR are the addresses of NODE before and after the
move.  Signal a `user-error' when a descendant would take the address of
another note.  The moved notes may take each other's old addresses."
  (let* ((moves (mapcar
                 (lambda (pair)
                   (list (car pair)
                         (autoslip-roam--rebase-descendant
                          (car pair) old-addr new-addr)
                         (cdr pair)))
                 (autoslip-roam--descendants-of old-addr)))
         (moving-ids (mapcar #'org-roam-node-id
                             (cons node (mapcar #'caddr moves))))
         (taken '()))
    (pcase-dolist (`(,_old ,new ,_node) moves)
      (let ((occupant (autoslip-roam--index-exists-p new)))
        (when (or (member new taken)
                  (and occupant
                       (not (member (org-roam-node-id occupant) moving-ids))))
          (user-error "Cannot reparent subtree: %s would collide with an existing note"
                      new)))
      (push new taken))
    moves))

(defun autoslip-roam-reparent (new-address)
  "Renumber the current note's folgezettel to NEW-ADDRESS.
Updates the #+title, the Parent Note entry, the old parent's Child Notes
entry, the new parent's Child Notes, and renames the file on disk
when `autoslip-roam-rename-files-on-reparent' is non-nil.
Does not touch descendants; use `autoslip-roam-reparent-subtree'
for that."
  (interactive (list (read-string "New folgezettel address: ")))
  (autoslip-roam--maybe-sync-db)
  (let* ((node (autoslip-roam--addressed-node-at-point))
         (old-address (autoslip-roam--node-address node))
         (new-address (autoslip-roam--canonicalize-root new-address)))
    (autoslip-roam--check-new-address old-address new-address)
    (unless (autoslip-roam-check-duplicate-index new-address)
      (user-error "Address %s is already in use" new-address))
    ;; Remove the forward link from the old parent
    (when-let* ((old-parent (autoslip-roam--parent-of-address old-address))
                (old-parent-file (org-roam-node-file old-parent)))
      (with-current-buffer (find-file-noselect old-parent-file)
        (autoslip-roam--remove-forward-link (org-roam-node-id node))
        (save-buffer)
        (org-roam-db-update-file old-parent-file)))
    ;; Rewrite this note
    (autoslip-roam--apply-reparent-to-node node old-address new-address t)
    ;; Add the forward link to the new parent
    (when-let* ((new-parent (autoslip-roam--parent-of-address new-address)))
      (autoslip-roam--insert-forward-link
       ;; NODE still has the old title, and the link shows the title.
       (org-roam-node-create
        :id (org-roam-node-id node)
        :title (autoslip-roam--retitle
                (org-roam-node-title node) old-address new-address))
       (org-roam-node-file new-parent)))
    (message "Reparented %s -> %s" old-address new-address)))

(defun autoslip-roam-reparent-subtree (new-address)
  "Renumber the current note AND all its descendants.
Every descendant keeps its place below the moved note.  Its address is
changed as described in `autoslip-roam--rebase-descendant': numbers and
letters are exchanged when NEW-ADDRESS needs the other kind of child.
The links between the notes use node IDs and stay valid.  The titles and
filenames of the descendants change, and so does the text of the links to
them in the Child Notes of their parents."
  (interactive (list (read-string "New folgezettel address for subtree root: ")))
  (autoslip-roam--maybe-sync-db)
  (let* ((node (autoslip-roam--addressed-node-at-point))
         (old-address (autoslip-roam--node-address node))
         (new-address (autoslip-roam--canonicalize-root new-address)))
    (autoslip-roam--check-new-address old-address new-address)
    ;; Plan every move before the first change, so that a collision
    ;; leaves the vault untouched.
    (let ((moves (autoslip-roam--plan-subtree-moves
                  node old-address new-address)))
      ;; Reparent the head first (this also swaps its parent pointer)
      (autoslip-roam-reparent new-address)
      ;; Then each descendant (top-down order is already the sort order)
      (let ((moved-files      ; old address -> file of the moved note
             (list (cons old-address
                         (org-roam-node-file
                          (org-roam-node-from-id (org-roam-node-id node)))))))
        (pcase-dolist (`(,old ,new ,descendant) moves)
          (push (cons old (autoslip-roam--apply-reparent-to-node
                           descendant old new))
                moved-files)
          ;; The parent moved earlier, so its file has its final name.
          (when-let* ((parent-file (cdr (assoc (autoslip-roam--parse-address old)
                                               moved-files)))
                      (title (org-roam-node-title descendant)))
            (autoslip-roam--update-forward-link
             (org-roam-node-id descendant)
             title (autoslip-roam--retitle title old new)
             parent-file))))
      (message "Reparented subtree %s -> %s (%d descendants)"
               old-address new-address (length moves)))))

;;; ============================================================================
;;; Minor mode
;;; ============================================================================

;;;###autoload
(define-minor-mode autoslip-roam-mode
  "Minor mode for automatic folgezettel backlink generation in org-roam."
  :global t
  :group 'autoslip-roam
  :lighter " FZ"
  (if autoslip-roam-mode
      (progn
        (add-hook 'org-roam-capture-new-node-hook
                  #'autoslip-roam--process-new-node)
        (advice-add 'org-insert-link :around
                    #'autoslip-roam--org-insert-link-advice))
    (remove-hook 'org-roam-capture-new-node-hook
                 #'autoslip-roam--process-new-node)
    (advice-remove 'org-insert-link
                   #'autoslip-roam--org-insert-link-advice)))

(provide 'autoslip-roam)

;;; autoslip-roam.el ends here

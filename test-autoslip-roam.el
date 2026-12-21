;;; test-autoslip-roam.el --- Tests for autoslip-roam -*- lexical-binding: t; -*-

;; Copyright (C) 2025-2026 Blaine Mooers
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Author: Blaine Mooers
;; Assisted-by: Claude:claude-opus-5-5

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Comprehensive test suite for autoslip-roam.el using ERT.
;; Run all tests with: M-x ert RET t RET
;; Or from the command line: make test-batch

;;; Code:

(require 'ert)
(require 'cl-lib)

;; Load the package being tested
(require 'autoslip-roam)

;;; ============================================================================
;;; Test Utilities and Mock Infrastructure
;;; ============================================================================

(defvar test-autoslip-roam--temp-dir nil
  "Temporary directory for test files.")

(defvar test-autoslip-roam--mock-nodes nil
  "List of mock nodes for testing.")

(defun test-autoslip-roam--create-mock-node (id title file)
  "Create a mock org-roam node with ID, TITLE, and FILE."
  (org-roam-node-create :id id :title title :file file))

(defmacro test-autoslip-roam--with-temp-dir (&rest body)
  "Execute BODY with a temporary directory set up and cleaned up."
  (declare (indent 0))
  `(let ((test-autoslip-roam--temp-dir (make-temp-file "autoslip-test-" t)))
     (unwind-protect
         (progn ,@body)
       (when (and test-autoslip-roam--temp-dir
                  (file-exists-p test-autoslip-roam--temp-dir))
         (delete-directory test-autoslip-roam--temp-dir t)))))

(defmacro test-autoslip-roam--with-mock-nodes (nodes &rest body)
  "Execute BODY with NODES as the result of `org-roam-node-list'."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'org-roam-node-list) (lambda () ,nodes)))
     ,@body))

(defun test-autoslip-roam--create-temp-org-file (filename content)
  "Create a temporary org file with FILENAME and CONTENT."
  (let ((filepath (expand-file-name filename test-autoslip-roam--temp-dir)))
    (with-temp-file filepath
      (insert content))
    filepath))

;;; ============================================================================
;;; Unit Tests: autoslip-roam--parse-address
;;; ============================================================================

(ert-deftest test-parse-address-single-number ()
  "Test parsing root addresses (canonical \"1.\" and legacy bare \"1\" have no parent)."
  (should (equal nil (autoslip-roam--parse-address "1.")))
  (should (equal nil (autoslip-roam--parse-address "7.")))
  (should (equal nil (autoslip-roam--parse-address "42.")))
  (should (equal nil (autoslip-roam--parse-address "123.")))
  ;; Legacy bare roots still resolve to no parent.
  (should (equal nil (autoslip-roam--parse-address "1")))
  (should (equal nil (autoslip-roam--parse-address "7")))
  (should (equal nil (autoslip-roam--parse-address "42")))
  (should (equal nil (autoslip-roam--parse-address "123"))))

(ert-deftest test-parse-address-dot-number ()
  "Test parsing dot-number addresses.  Parent of a subtopic is the canonical root \"N.\"."
  (should (equal "1." (autoslip-roam--parse-address "1.2")))
  (should (equal "1." (autoslip-roam--parse-address "1.13")))
  (should (equal "7." (autoslip-roam--parse-address "7.1")))
  (should (equal "42." (autoslip-roam--parse-address "42.99"))))

(ert-deftest test-parse-address-single-letter ()
  "Test parsing addresses ending with single letter."
  (should (equal "1.2" (autoslip-roam--parse-address "1.2a")))
  (should (equal "1.13" (autoslip-roam--parse-address "1.13b")))
  (should (equal "7.1" (autoslip-roam--parse-address "7.1z"))))

(ert-deftest test-parse-address-extended-letters ()
  "Test parsing addresses ending with extended letter sequences (aa, ab, etc.)."
  (should (equal "1.13" (autoslip-roam--parse-address "1.13aa")))
  (should (equal "1.13" (autoslip-roam--parse-address "1.13az")))
  (should (equal "1.13" (autoslip-roam--parse-address "1.13ba")))
  (should (equal "1.2" (autoslip-roam--parse-address "1.2aaa"))))

(ert-deftest test-parse-address-number-after-letter ()
  "Test parsing addresses ending with number after letter."
  (should (equal "1.2a" (autoslip-roam--parse-address "1.2a1")))
  (should (equal "1.2a" (autoslip-roam--parse-address "1.2a15")))
  (should (equal "1.13aa" (autoslip-roam--parse-address "1.13aa5"))))

(ert-deftest test-parse-address-complex-chains ()
  "Test parsing complex folgezettel chains."
  (should (equal "1.2a3" (autoslip-roam--parse-address "1.2a3b")))
  (should (equal "1.2a3b" (autoslip-roam--parse-address "1.2a3b4")))
  (should (equal "1.2a3c5" (autoslip-roam--parse-address "1.2a3c5d")))
  (should (equal "1.2a3c5d" (autoslip-roam--parse-address "1.2a3c5d7")))
  (should (equal "1.2a3c5d7" (autoslip-roam--parse-address "1.2a3c5d7a"))))

(ert-deftest test-parse-address-invalid-input ()
  "Test parsing invalid inputs."
  (should (equal nil (autoslip-roam--parse-address nil)))
  (should (equal nil (autoslip-roam--parse-address "")))
  (should (equal nil (autoslip-roam--parse-address "abc"))))

;;; ============================================================================
;;; Unit Tests: autoslip-roam--ancestor-p
;;; ============================================================================

(ert-deftest test-ancestor-p-siblings-are-not-descendants ()
  "A digit prefix does not make one address the ancestor of another.

\"1.14\" begins with the string \"1.1\", but both are children of the root
\"1.\".  A `string-prefix-p' test here made `autoslip-roam-reparent-subtree'
drag whole sibling subtrees along with a move."
  (should-not (autoslip-roam--ancestor-p "1.1" "1.14"))
  (should-not (autoslip-roam--ancestor-p "1.1" "1.10"))
  (should-not (autoslip-roam--ancestor-p "1.1" "1.14a"))
  (should-not (autoslip-roam--ancestor-p "1.2" "1.26"))
  (should-not (autoslip-roam--ancestor-p "7.4" "7.40"))
  ;; A letter-suffixed sibling is likewise not a descendant.
  (should-not (autoslip-roam--ancestor-p "1.2a" "1.2ab5")))

(ert-deftest test-ancestor-p-true-descendants ()
  "Every address on the parent chain is an ancestor."
  (should (autoslip-roam--ancestor-p "1.1" "1.1a"))
  (should (autoslip-roam--ancestor-p "1.1" "1.1a3"))
  (should (autoslip-roam--ancestor-p "1.1" "1.1a3b"))
  (should (autoslip-roam--ancestor-p "1.1a" "1.1a3b"))
  (should (autoslip-roam--ancestor-p "7.4" "7.4a"))
  ;; Roots own their whole subtree, in canonical and legacy bare form.
  (should (autoslip-roam--ancestor-p "1." "1.14"))
  (should (autoslip-roam--ancestor-p "1." "1.14a2"))
  (should (autoslip-roam--ancestor-p "1" "1.14")))

(ert-deftest test-ancestor-p-is-proper-and-total ()
  "An address is not its own ancestor, and junk input yields nil."
  (should-not (autoslip-roam--ancestor-p "1.1" "1.1"))
  (should-not (autoslip-roam--ancestor-p "1." "1."))
  (should-not (autoslip-roam--ancestor-p "2." "1.14"))
  (should-not (autoslip-roam--ancestor-p nil "1.1a"))
  (should-not (autoslip-roam--ancestor-p "1.1" nil))
  (should-not (autoslip-roam--ancestor-p "1.1" "abc")))

;;; ============================================================================
;;; Unit Tests: autoslip-roam--extract-from-title
;;; ============================================================================

(ert-deftest test-extract-from-title-basic ()
  "Test extracting folgezettel from basic titles.
Bare-integer roots are canonicalized to the trailing-period form."
  (should (equal "1." (autoslip-roam--extract-from-title "1 Introduction")))
  (should (equal "1." (autoslip-roam--extract-from-title "1. Introduction")))
  (should (equal "1.2" (autoslip-roam--extract-from-title "1.2 Methods")))
  (should (equal "1.2a" (autoslip-roam--extract-from-title "1.2a Details"))))

(ert-deftest test-extract-from-title-complex ()
  "Test extracting complex folgezettel from titles."
  (should (equal "1.13" (autoslip-roam--extract-from-title "1.13 Topic")))
  (should (equal "1.13aa" (autoslip-roam--extract-from-title "1.13aa Extended")))
  (should (equal "1.2a3c5d7a" (autoslip-roam--extract-from-title "1.2a3c5d7a Deep Chain"))))

(ert-deftest test-extract-from-title-address-only ()
  "Test extracting when title is just the address.  Roots are canonicalized."
  (should (equal "7." (autoslip-roam--extract-from-title "7")))
  (should (equal "7." (autoslip-roam--extract-from-title "7.")))
  (should (equal "7.1" (autoslip-roam--extract-from-title "7.1")))
  (should (equal "7.1a" (autoslip-roam--extract-from-title "7.1a"))))

(ert-deftest test-extract-from-title-no-match ()
  "Test extraction when no folgezettel is present."
  (should (equal nil (autoslip-roam--extract-from-title "Introduction to Topic")))
  (should (equal nil (autoslip-roam--extract-from-title "Notes on Methods")))
  (should (equal nil (autoslip-roam--extract-from-title nil)))
  (should (equal nil (autoslip-roam--extract-from-title ""))))

(ert-deftest test-extract-from-title-embedded-numbers ()
  "Test extraction does not match embedded numbers incorrectly."
  ;; Should match the leading folgezettel only (root is canonicalized to \"1.\")
  (should (equal "1." (autoslip-roam--extract-from-title "1 Chapter with 42 pages")))
  (should (equal "2.3" (autoslip-roam--extract-from-title "2.3 Analysis of Year 2024"))))

(ert-deftest test-extract-from-title-multiple-periods ()
  "Test that an address with more than one period is not extracted.
Neither the whole string nor a part of it (1.2 or 2.3) may match."
  (should (equal nil (autoslip-roam--extract-from-title "1.2.3 Bad address")))
  (should (equal nil (autoslip-roam--extract-from-title "1.2.3")))
  (should (equal nil (autoslip-roam--extract-from-title "1.2.3a Bad address")))
  (should (equal nil (autoslip-roam--extract-from-title "1.2a.3 Bad address")))
  (should (equal nil (autoslip-roam--extract-from-title "Version 1.2.3 notes")))
  (should (equal nil (autoslip-roam--parse-address "1.2.3")))
  ;; A valid leading address still wins over a later invalid one.
  (should (equal "2.3" (autoslip-roam--extract-from-title "2.3 About 1.2.3")))
  ;; A period that ends a sentence does not spoil the address before it.
  (should (equal "1.2" (autoslip-roam--extract-from-title "See 1.2. Then")))
  ;; The index of indices keeps its address.
  (should (equal "00.0" (autoslip-roam--extract-from-title "00.0 Index of Indices"))))

;;; ============================================================================
;;; Unit Tests: autoslip-roam--next-letter-sequence
;;; ============================================================================

(ert-deftest test-next-letter-sequence-basic ()
  "Test basic letter increment."
  (should (equal "b" (autoslip-roam--next-letter-sequence "a")))
  (should (equal "c" (autoslip-roam--next-letter-sequence "b")))
  (should (equal "z" (autoslip-roam--next-letter-sequence "y"))))

(ert-deftest test-next-letter-sequence-wraparound ()
  "Test letter wraparound from z to aa."
  (should (equal "aa" (autoslip-roam--next-letter-sequence "z"))))

(ert-deftest test-next-letter-sequence-double-letters ()
  "Test double letter sequences."
  (should (equal "ab" (autoslip-roam--next-letter-sequence "aa")))
  (should (equal "az" (autoslip-roam--next-letter-sequence "ay")))
  (should (equal "ba" (autoslip-roam--next-letter-sequence "az")))
  (should (equal "bb" (autoslip-roam--next-letter-sequence "ba"))))

(ert-deftest test-next-letter-sequence-zz-wraparound ()
  "Test wraparound from zz to aaa."
  (should (equal "aaa" (autoslip-roam--next-letter-sequence "zz"))))

(ert-deftest test-next-letter-sequence-triple-letters ()
  "Test triple letter sequences."
  (should (equal "aab" (autoslip-roam--next-letter-sequence "aaa")))
  (should (equal "baa" (autoslip-roam--next-letter-sequence "azz"))))

;;; ============================================================================
;;; Unit Tests: Validation Functions
;;; ============================================================================

(ert-deftest test-validate-no-multiple-periods-valid ()
  "Test that single or no period is valid."
  (should (equal nil (autoslip-roam--validate-no-multiple-periods "1")))
  (should (equal nil (autoslip-roam--validate-no-multiple-periods "1.2")))
  (should (equal nil (autoslip-roam--validate-no-multiple-periods "1.2a3b"))))

(ert-deftest test-validate-no-multiple-periods-invalid ()
  "Test that multiple periods are invalid."
  (should (stringp (autoslip-roam--validate-no-multiple-periods "1.2.3")))
  (should (stringp (autoslip-roam--validate-no-multiple-periods "1.2.3.4")))
  (should (string-match-p "Only one period"
                          (autoslip-roam--validate-no-multiple-periods "1.2.3"))))

(ert-deftest test-validate-no-invalid-characters-valid ()
  "Test valid characters pass validation."
  (should (equal nil (autoslip-roam--validate-no-invalid-characters "1")))
  (should (equal nil (autoslip-roam--validate-no-invalid-characters "1.2")))
  (should (equal nil (autoslip-roam--validate-no-invalid-characters "1.2a3b4c")))
  (should (equal nil (autoslip-roam--validate-no-invalid-characters "42.99zz"))))

(ert-deftest test-validate-no-invalid-characters-uppercase ()
  "Test uppercase letters are invalid."
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1.2A")))
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1.2aB"))))

(ert-deftest test-validate-no-invalid-characters-special ()
  "Test special characters are invalid."
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1.2a!")))
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1/2")))
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1,2")))
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1*2")))
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1?2"))))

(ert-deftest test-validate-alternating-segments ()
  "Segments of letters and digits alternate in valid addresses."
  (should (equal nil (autoslip-roam-validate-address-full "1")))
  (should (equal nil (autoslip-roam-validate-address-full "1.2")))
  (should (equal nil (autoslip-roam-validate-address-full "1.2a")))
  (should (equal nil (autoslip-roam-validate-address-full "1.2a3")))
  (should (equal nil (autoslip-roam-validate-address-full "1.2a3b")))
  (should (equal nil (autoslip-roam-validate-address-full "1.2aa")))
  (should (equal nil (autoslip-roam-validate-address-full "1.2aaa3bbb"))))

(ert-deftest test-validate-child-for-parent-number-parent ()
  "Test child validation when parent ends with number."
  ;; Valid: letter child
  (should (equal nil (autoslip-roam--validate-child-for-parent "1.2" "a")))
  (should (equal nil (autoslip-roam--validate-child-for-parent "1.2" "aa")))
  ;; Valid: dot-number child
  (should (equal nil (autoslip-roam--validate-child-for-parent "1" ".2")))
  ;; Invalid: bare number child (without dot)
  (should (stringp (autoslip-roam--validate-child-for-parent "1.2" "3"))))

(ert-deftest test-validate-child-for-parent-letter-parent ()
  "Test child validation when parent ends with letter."
  ;; Valid: number child
  (should (equal nil (autoslip-roam--validate-child-for-parent "1.2a" "1")))
  (should (equal nil (autoslip-roam--validate-child-for-parent "1.2a" "15")))
  ;; Invalid: letter child
  (should (stringp (autoslip-roam--validate-child-for-parent "1.2a" "b"))))

(ert-deftest test-validate-address-valid ()
  "Test complete address validation for valid addresses."
  (should (autoslip-roam-validate-address "1"))
  (should (autoslip-roam-validate-address "1.2"))
  (should (autoslip-roam-validate-address "1.2a"))
  (should (autoslip-roam-validate-address "1.2a3"))
  (should (autoslip-roam-validate-address "1.13aa"))
  (should (autoslip-roam-validate-address "42.99zz15")))

(ert-deftest test-validate-address-invalid ()
  "Test complete address validation for invalid addresses."
  (should (equal nil (autoslip-roam-validate-address nil)))
  (should (equal nil (autoslip-roam-validate-address "")))
  (should (equal nil (autoslip-roam-validate-address "1.2.3")))
  (should (equal nil (autoslip-roam-validate-address "1.2A")))
  (should (equal nil (autoslip-roam-validate-address "abc"))))

(ert-deftest test-validate-address-full-returns-errors ()
  "Test that validate-address-full returns error list for invalid addresses."
  (should (equal nil (autoslip-roam-validate-address-full "1.2a")))
  (should (listp (autoslip-roam-validate-address-full "1.2.3")))
  (should (listp (autoslip-roam-validate-address-full "1.2A")))
  (should (> (length (autoslip-roam-validate-address-full "1.2.3!A")) 1)))

(ert-deftest test-validate-new-child-valid ()
  "Test validation of valid parent-child relationships."
  (should (equal nil (autoslip-roam-validate-new-child "1" "1.1")))
  (should (equal nil (autoslip-roam-validate-new-child "1.2" "1.2a")))
  (should (equal nil (autoslip-roam-validate-new-child "1.2a" "1.2a1")))
  (should (equal nil (autoslip-roam-validate-new-child "1.13" "1.13aa"))))

(ert-deftest test-validate-new-child-invalid ()
  "Test validation of invalid parent-child relationships."
  ;; Child does not start with parent
  (should (listp (autoslip-roam-validate-new-child "1.2" "1.3a")))
  ;; Child identical to parent
  (should (listp (autoslip-roam-validate-new-child "1.2" "1.2")))
  ;; Invalid child suffix
  (should (listp (autoslip-roam-validate-new-child "1.2a" "1.2ab"))))

;;; ============================================================================
;;; Unit Tests: autoslip-roam-suggest-next-child
;;; ============================================================================

(ert-deftest test-suggest-next-child-root-number ()
  "Test suggestions for root parents (canonical \"7.\" and legacy bare \"7\")."
  (test-autoslip-roam--with-mock-nodes '()
    (should (equal '("7.1") (autoslip-roam-suggest-next-child "7.")))
    (should (equal '("7.1") (autoslip-roam-suggest-next-child "7")))))

(ert-deftest test-suggest-next-child-root-with-existing ()
  "Test suggestions for root with existing children.
Both the canonical \"7.\" and legacy bare \"7\" should resolve to the same
first available child because `extract-from-title' canonicalizes."
  (let* ((child1 (test-autoslip-roam--create-mock-node "id1" "7.1 First" "/tmp/7-1.org"))
         (child2 (test-autoslip-roam--create-mock-node "id2" "7.2 Second" "/tmp/7-2.org"))
         (nodes (list child1 child2)))
    (test-autoslip-roam--with-mock-nodes nodes
      (should (equal '("7.3") (autoslip-roam-suggest-next-child "7.")))
      (should (equal '("7.3") (autoslip-roam-suggest-next-child "7"))))))

(ert-deftest test-suggest-next-child-dot-number ()
  "Test suggestions for dot-number parents."
  (test-autoslip-roam--with-mock-nodes '()
    (let ((suggestions (autoslip-roam-suggest-next-child "7.1")))
      (should (equal '("7.1a") suggestions)))))

(ert-deftest test-suggest-next-child-dot-number-with-existing ()
  "Test suggestions for dot-number with existing letter children."
  (let* ((child1 (test-autoslip-roam--create-mock-node "id1" "7.1a First" "/tmp/7-1a.org"))
         (child2 (test-autoslip-roam--create-mock-node "id2" "7.1b Second" "/tmp/7-1b.org"))
         (nodes (list child1 child2)))
    (test-autoslip-roam--with-mock-nodes nodes
      (let ((suggestions (autoslip-roam-suggest-next-child "7.1")))
        (should (equal '("7.1c") suggestions))))))

(ert-deftest test-suggest-next-child-letter-ending ()
  "Test suggestions for letter-ending parents."
  (test-autoslip-roam--with-mock-nodes '()
    (let ((suggestions (autoslip-roam-suggest-next-child "7.1a")))
      (should (equal '("7.1a1") suggestions)))))

(ert-deftest test-suggest-next-child-letter-ending-with-existing ()
  "Test suggestions for letter-ending with existing number children."
  (let* ((child1 (test-autoslip-roam--create-mock-node "id1" "7.1a1 First" "/tmp/7-1a1.org"))
         (child2 (test-autoslip-roam--create-mock-node "id2" "7.1a2 Second" "/tmp/7-1a2.org"))
         (nodes (list child1 child2)))
    (test-autoslip-roam--with-mock-nodes nodes
      (let ((suggestions (autoslip-roam-suggest-next-child "7.1a")))
        (should (equal '("7.1a3") suggestions))))))

(ert-deftest test-suggest-next-child-extended-letters ()
  "Test suggestions handle extended letter sequences (z -> aa)."
  (let* ((children (cl-loop for i from 1 to 26
                            for letter = (char-to-string (+ ?a (1- i)))
                            collect (test-autoslip-roam--create-mock-node
                                     (format "id%d" i)
                                     (format "7.1%s Child" letter)
                                     (format "/tmp/7-1%s.org" letter))))
         (nodes children))
    (test-autoslip-roam--with-mock-nodes nodes
      (let ((suggestions (autoslip-roam-suggest-next-child "7.1")))
        (should (equal '("7.1aa") suggestions))))))

;; "aa" comes before "z" in the dictionary but after it in the sequence of
;; children, so the suggestion has to compare lengths first.
(ert-deftest test-suggest-next-child-after-double-letters ()
  "After \"z\", \"aa\", and \"ab\" the suggestion is \"ac\", not \"aa\" again."
  (test-autoslip-roam--with-mock-nodes
      (mapcar (lambda (letters)
                (test-autoslip-roam--create-mock-node
                 letters (format "7.1%s Child" letters) "/tmp/child.org"))
              '("aa" "z" "b" "ab"))
    (should (equal '("7.1ac") (autoslip-roam-suggest-next-child "7.1")))))

(ert-deftest test-suggest-next-child-invalid-parent ()
  "Test that invalid parent returns nil."
  (test-autoslip-roam--with-mock-nodes '()
    (should (equal nil (autoslip-roam-suggest-next-child "1.2.3")))
    (should (equal nil (autoslip-roam-suggest-next-child "")))))

;;; ============================================================================
;;; Unit Tests: autoslip-roam--find-parent-node
;;; ============================================================================

(ert-deftest test-find-parent-node-exists ()
  "Test finding a parent node that exists.
Title is stored as \"7. Parent Topic\" in canonical form."
  (let* ((parent (test-autoslip-roam--create-mock-node "parent-id" "7. Parent Topic" "/tmp/7.org"))
         (nodes (list parent)))
    (test-autoslip-roam--with-mock-nodes nodes
      (let ((result (autoslip-roam--find-parent-node "7.")))
        (should result)
        (should (equal "parent-id" (org-roam-node-id result)))))))

(ert-deftest test-find-parent-node-not-exists ()
  "Test finding a parent node that does not exist."
  (let* ((other (test-autoslip-roam--create-mock-node "other-id" "8. Other Topic" "/tmp/8.org"))
         (nodes (list other)))
    (test-autoslip-roam--with-mock-nodes nodes
      (let ((result (autoslip-roam--find-parent-node "7.")))
        (should (equal nil result))))))

(ert-deftest test-find-parent-node-multiple-nodes ()
  "Test finding parent among multiple nodes.
The root note is written in canonical form \"1. First\"; lookup by both
the canonical \"1.\" and the legacy bare \"1\" succeeds."
  (let* ((node1 (test-autoslip-roam--create-mock-node "id1" "1. First" "/tmp/1.org"))
         (node2 (test-autoslip-roam--create-mock-node "id2" "1.2 Second" "/tmp/1-2.org"))
         (node3 (test-autoslip-roam--create-mock-node "id3" "1.2a Third" "/tmp/1-2a.org"))
         (nodes (list node1 node2 node3)))
    (test-autoslip-roam--with-mock-nodes nodes
      (should (equal "id2" (org-roam-node-id (autoslip-roam--find-parent-node "1.2"))))
      (should (equal "id1" (org-roam-node-id (autoslip-roam--find-parent-node "1.")))))))

(ert-deftest test-find-parent-node-nil-address ()
  "Test finding parent with nil address returns nil."
  (test-autoslip-roam--with-mock-nodes '()
    (should (equal nil (autoslip-roam--find-parent-node nil)))))

;;; ============================================================================
;;; Unit Tests: autoslip-roam--index-exists-p
;;; ============================================================================

(ert-deftest test-index-exists-p-found ()
  "Test that existing index is found."
  (let* ((node (test-autoslip-roam--create-mock-node "id1" "1.2a Topic" "/tmp/1-2a.org"))
         (nodes (list node)))
    (test-autoslip-roam--with-mock-nodes nodes
      (should (autoslip-roam--index-exists-p "1.2a")))))

(ert-deftest test-index-exists-p-not-found ()
  "Test that non-existing index is not found."
  (let* ((node (test-autoslip-roam--create-mock-node "id1" "1.2a Topic" "/tmp/1-2a.org"))
         (nodes (list node)))
    (test-autoslip-roam--with-mock-nodes nodes
      (should (equal nil (autoslip-roam--index-exists-p "1.2b"))))))

;;; ============================================================================
;;; Integration Tests: Link Insertion Functions
;;; ============================================================================

(ert-deftest test-insert-backlink-creates-heading ()
  "Test that insert-backlink creates the Parent Note heading."
  (test-autoslip-roam--with-temp-dir
    (let* ((child-file (test-autoslip-roam--create-temp-org-file
                        "child.org"
                        "#+title: 1.2a Child Topic\n\nContent here."))
           (parent-node (test-autoslip-roam--create-mock-node
                         "parent-id" "1.2 Parent Topic" "/tmp/parent.org"))
           (autoslip-roam-backlink-heading "Parent Note"))
      (with-current-buffer (find-file-noselect child-file)
        (autoslip-roam--insert-backlink parent-node)
        (goto-char (point-min))
        (should (search-forward "* Parent Note" nil t))
        (should (search-forward "[[id:parent-id]" nil t))
        (kill-buffer)))))

(ert-deftest test-insert-backlink-uses-description ()
  "Test that insert-backlink uses the configured description."
  (test-autoslip-roam--with-temp-dir
    (let* ((child-file (test-autoslip-roam--create-temp-org-file
                        "child.org"
                        "#+title: 1.2a Child Topic\n"))
           (parent-node (test-autoslip-roam--create-mock-node
                         "parent-id" "1.2 Parent Topic" "/tmp/parent.org"))
           (autoslip-roam-parent-link-description "Parent note"))
      (with-current-buffer (find-file-noselect child-file)
        (autoslip-roam--insert-backlink parent-node)
        (goto-char (point-min))
        (should (search-forward "[[id:parent-id][Parent note]]" nil t))
        (kill-buffer)))))

(ert-deftest test-insert-forward-link-creates-heading ()
  "Test that insert-forward-link creates the Child Notes heading."
  (test-autoslip-roam--with-temp-dir
    (let* ((parent-file (test-autoslip-roam--create-temp-org-file
                         "parent.org"
                         "#+title: 1.2 Parent Topic\n\nContent here."))
           (child-node (test-autoslip-roam--create-mock-node
                        "child-id" "1.2a Child Topic" parent-file))
           (autoslip-roam-forward-link-heading "Child Notes"))
      ;; Mock org-roam-db-update-file to avoid database errors
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        (autoslip-roam--insert-forward-link child-node parent-file)
        (with-current-buffer (find-file-noselect parent-file)
          (goto-char (point-min))
          (should (search-forward "* Child Notes" nil t))
          (should (search-forward "[[id:child-id]" nil t))
          (kill-buffer))))))

(defun test-autoslip-roam--forward-link-result (content child-id child-title)
  "Insert a forward link into a parent file holding CONTENT; return the text.
The link points to a mock child with CHILD-ID and CHILD-TITLE."
  (test-autoslip-roam--with-temp-dir
    (let* ((parent-file (test-autoslip-roam--create-temp-org-file
                         "parent.org" content))
           (child-node (test-autoslip-roam--create-mock-node
                        child-id child-title parent-file))
           (autoslip-roam-forward-link-heading "Child Notes")
           (autoslip-roam-child-link-description nil)
           (autoslip-roam-link-storage 'headings))
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        (autoslip-roam--insert-forward-link child-node parent-file)
        (with-current-buffer (find-file-noselect parent-file)
          (prog1 (buffer-string)
            (kill-buffer)))))))

(ert-deftest test-insert-forward-link-appends-at-bottom ()
  "A new child link goes below the links already under Child Notes."
  (should
   (equal
    (test-autoslip-roam--forward-link-result
     "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n[[id:b][1.2b B]]\n"
     "c" "1.2c C")
    "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n[[id:b][1.2b B]]\n[[id:c][1.2c C]]\n")))

(ert-deftest test-insert-forward-link-stays-inside-section ()
  "The new link stays above the next heading and its blank separator."
  (should
   (equal
    (test-autoslip-roam--forward-link-result
     "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n\n* Cross References\n[[id:x][9.1 X]]\n"
     "b" "1.2b B")
    "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n[[id:b][1.2b B]]\n\n* Cross References\n[[id:x][9.1 X]]\n")))

(ert-deftest test-insert-forward-link-empty-section ()
  "With no links yet, the link goes directly under the heading."
  (should
   (equal
    (test-autoslip-roam--forward-link-result
     "#+title: 1.2 Parent\n\n* Child Notes\n\n* Cross References\n"
     "a" "1.2a A")
    "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n\n* Cross References\n")))

(ert-deftest test-insert-forward-link-no-final-newline ()
  "A list that ends the file without a newline still gains a new line."
  (should
   (equal
    (test-autoslip-roam--forward-link-result
     "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]"
     "b" "1.2b B")
    "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n[[id:b][1.2b B]]\n")))

(ert-deftest test-insert-forward-link-keeps-blank-line-spacing ()
  "A list with blank lines between the links keeps that spacing."
  (should
   (equal
    (test-autoslip-roam--forward-link-result
     "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n\n[[id:b][1.2b B]]\n"
     "c" "1.2c C")
    "#+title: 1.2 Parent\n\n* Child Notes\n[[id:a][1.2a A]]\n\n[[id:b][1.2b B]]\n\n[[id:c][1.2c C]]\n")))

(ert-deftest test-reverse-link-list-region ()
  "`autoslip-roam-reverse-link-list' reverses the lines of a region."
  (with-temp-buffer
    (insert "* Child Notes\n[[id:c][1.2c C]]\n[[id:b][1.2b B]]\n[[id:a][1.2a A]]\n* Next\n")
    (goto-char (point-min))
    (forward-line 1)
    (let ((beg (point)))
      (forward-line 3)
      (autoslip-roam-reverse-link-list beg (point)))
    (should (equal (buffer-string)
                   "* Child Notes\n[[id:a][1.2a A]]\n[[id:b][1.2b B]]\n[[id:c][1.2c C]]\n* Next\n"))))

(ert-deftest test-reverse-link-list-keeps-blank-lines ()
  "Blank lines keep their positions when the links are reversed."
  (with-temp-buffer
    (insert "* Child Notes\n[[id:c][C]]\n\n[[id:b][B]]\n\n[[id:a][A]]\n")
    (goto-char (point-min))
    (forward-line 1)
    (autoslip-roam-reverse-link-list (point) (point-max))
    (should (equal (buffer-string)
                   "* Child Notes\n[[id:a][A]]\n\n[[id:b][B]]\n\n[[id:c][C]]\n"))))

(ert-deftest test-reverse-link-list-partial-lines ()
  "A region that starts and ends inside lines is widened to whole lines."
  (with-temp-buffer
    (insert "[[id:c][C]]\n[[id:b][B]]\n[[id:a][A]]\n")
    (autoslip-roam-reverse-link-list 5 (- (point-max) 4))
    (should (equal (buffer-string)
                   "[[id:a][A]]\n[[id:b][B]]\n[[id:c][C]]\n"))))

(ert-deftest test-reverse-link-list-section-without-region ()
  "Without a region, the command reverses the section around point."
  (with-temp-buffer
    (insert "* Parent Note\n[[id:p][P]]\n\n* Child Notes\n[[id:b][B]]\n[[id:a][A]]\n\n* Next\n[[id:x][X]]\n")
    (goto-char (point-min))
    (search-forward "[[id:b]")
    (call-interactively #'autoslip-roam-reverse-link-list)
    (should (equal (buffer-string)
                   "* Parent Note\n[[id:p][P]]\n\n* Child Notes\n[[id:a][A]]\n[[id:b][B]]\n\n* Next\n[[id:x][X]]\n"))))

(ert-deftest test-insert-forward-link-uses-title ()
  "Test that insert-forward-link uses child title as description."
  (test-autoslip-roam--with-temp-dir
    (let* ((parent-file (test-autoslip-roam--create-temp-org-file
                         "parent.org"
                         "#+title: 1.2 Parent Topic\n"))
           (child-node (test-autoslip-roam--create-mock-node
                        "child-id" "1.2a Child Topic" parent-file))
           (autoslip-roam-child-link-description nil))
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        (autoslip-roam--insert-forward-link child-node parent-file)
        (with-current-buffer (find-file-noselect parent-file)
          (goto-char (point-min))
          (should (search-forward "[[id:child-id][1.2a Child Topic]]" nil t))
          (kill-buffer))))))

(ert-deftest test-insert-crosslink-creates-heading ()
  "Test that insert-crosslink creates the Cross References heading."
  (test-autoslip-roam--with-temp-dir
    (let* ((target-file (test-autoslip-roam--create-temp-org-file
                         "target.org"
                         "#+title: Target Note\n\nContent."))
           (source-node (test-autoslip-roam--create-mock-node
                         "source-id" "Source Note" "/tmp/source.org"))
           (target-node (test-autoslip-roam--create-mock-node
                         "target-id" "Target Note" target-file))
           (autoslip-roam-crosslink-heading "Cross References"))
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        (autoslip-roam--insert-crosslink target-node source-node target-file)
        (with-current-buffer (find-file-noselect target-file)
          (goto-char (point-min))
          (should (search-forward "* Cross References" nil t))
          (should (search-forward "[[id:source-id][Source Note]]" nil t))
          (kill-buffer))))))

(ert-deftest test-insert-crosslink-prevents-duplicates ()
  "Test that insert-crosslink does not create duplicate links."
  (test-autoslip-roam--with-temp-dir
    (let* ((target-file (test-autoslip-roam--create-temp-org-file
                         "target.org"
                         "#+title: Target Note\n\n* Cross References\n[[id:source-id][Source Note]]\n"))
           (source-node (test-autoslip-roam--create-mock-node
                         "source-id" "Source Note" "/tmp/source.org"))
           (target-node (test-autoslip-roam--create-mock-node
                         "target-id" "Target Note" target-file)))
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        (autoslip-roam--insert-crosslink target-node source-node target-file)
        (with-current-buffer (find-file-noselect target-file)
          (goto-char (point-min))
          ;; Count occurrences - should be exactly 1
          (let ((count 0))
            (while (search-forward "[[id:source-id]" nil t)
              (setq count (1+ count)))
            (should (equal 1 count)))
          (kill-buffer))))))

;;; ============================================================================
;;; Integration Tests: Bidirectional Link Creation
;;; ============================================================================

(ert-deftest test-bidirectional-links-in-parent-and-child ()
  "Test that both parent and child get appropriate links."
  (test-autoslip-roam--with-temp-dir
    (let* ((parent-file (test-autoslip-roam--create-temp-org-file
                         "parent.org"
                         "#+title: 7.1 Parent Topic\n\nParent content."))
           (child-file (test-autoslip-roam--create-temp-org-file
                        "child.org"
                        "#+title: 7.1a Child Topic\n\nChild content."))
           (parent-node (test-autoslip-roam--create-mock-node
                         "parent-id" "7.1 Parent Topic" parent-file))
           (child-node (test-autoslip-roam--create-mock-node
                        "child-id" "7.1a Child Topic" child-file)))
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        ;; Insert backlink in child
        (with-current-buffer (find-file-noselect child-file)
          (autoslip-roam--insert-backlink parent-node)
          (save-buffer))
        ;; Insert forward link in parent
        (autoslip-roam--insert-forward-link child-node parent-file)

        ;; Verify child has parent link
        (with-current-buffer (find-file-noselect child-file)
          (goto-char (point-min))
          (should (search-forward "* Parent Note" nil t))
          (should (search-forward "[[id:parent-id]" nil t))
          (kill-buffer))

        ;; Verify parent has child link
        (with-current-buffer (find-file-noselect parent-file)
          (goto-char (point-min))
          (should (search-forward "* Child Notes" nil t))
          (should (search-forward "[[id:child-id]" nil t))
          (kill-buffer))))))

;;; ============================================================================
;;; Integration Tests: Mode Activation
;;; ============================================================================

(ert-deftest test-mode-activation ()
  "Test that mode can be activated and deactivated."
  (unwind-protect
      (progn
        ;; Activate mode
        (autoslip-roam-mode 1)
        (should (equal t autoslip-roam-mode))
        (should (member 'autoslip-roam--process-new-node
                        org-roam-capture-new-node-hook))

        ;; Deactivate mode
        (autoslip-roam-mode -1)
        (should (equal nil autoslip-roam-mode))
        (should (not (member 'autoslip-roam--process-new-node
                             org-roam-capture-new-node-hook))))
    ;; Cleanup
    (autoslip-roam-mode -1)))

;;; ============================================================================
;;; Regression Tests
;;; ============================================================================

(ert-deftest test-regression-multidigit-numbers ()
  "Regression: Multi-digit numbers should be handled correctly.
Parent of a dot-number address is the canonical root \"N.\" (trailing period)."
  (should (equal "1." (autoslip-roam--parse-address "1.123")))
  (should (equal "1.123" (autoslip-roam--parse-address "1.123a")))
  (should (equal "1.123a" (autoslip-roam--parse-address "1.123a456"))))

(ert-deftest test-regression-extended-alphabet-parent ()
  "Regression: Extended alphabet sequences should parse to correct parent."
  ;; aa, ab, etc. are children of 1.2, not 1.2a
  (should (equal "1.2" (autoslip-roam--parse-address "1.2aa")))
  (should (equal "1.2" (autoslip-roam--parse-address "1.2ab")))
  (should (equal "1.2" (autoslip-roam--parse-address "1.2zz")))
  (should (equal "1.2" (autoslip-roam--parse-address "1.2aaa"))))

(ert-deftest test-regression-deep-chains ()
  "Regression: Very deep chains should be handled."
  (should (equal "1.2a3b4c5d6e7f8g9h"
                 (autoslip-roam--parse-address "1.2a3b4c5d6e7f8g9h10")))
  (should (equal "1.2a3b4c5d6e7f8g9h10"
                 (autoslip-roam--parse-address "1.2a3b4c5d6e7f8g9h10i"))))

(ert-deftest test-regression-title-with-numbers ()
  "Regression: Titles containing numbers should extract correctly."
  (should (equal "1.2" (autoslip-roam--extract-from-title "1.2 Chapter 5 Analysis")))
  (should (equal "3.14" (autoslip-roam--extract-from-title "3.14 Pi Discussion"))))

(ert-deftest test-regression-case-sensitivity ()
  "Regression: Uppercase letters should be rejected."
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1.2A")))
  (should (stringp (autoslip-roam--validate-no-invalid-characters "1.2aB3")))
  (should (equal nil (autoslip-roam-validate-address "1.2A"))))

;;; ============================================================================
;;; Edge Case Tests
;;; ============================================================================

(ert-deftest test-edge-empty-title ()
  "Test handling of empty titles."
  (should (equal nil (autoslip-roam--extract-from-title "")))
  (should (equal nil (autoslip-roam--extract-from-title nil))))

(ert-deftest test-edge-whitespace-title ()
  "Test handling of whitespace-only titles."
  (should (equal nil (autoslip-roam--extract-from-title "   ")))
  (should (equal nil (autoslip-roam--extract-from-title "\t\n"))))

(ert-deftest test-edge-very-long-address ()
  "Test handling of very long addresses."
  (let ((long-addr "1.2a3b4c5d6e7f8g9h10i11j12k13l14m15n16o17p18q19r20s21t22u23v24w25x26y27z28"))
    (should (autoslip-roam-validate-address long-addr))))

(ert-deftest test-edge-single-letter-all ()
  "Test all single letters work correctly."
  (dolist (letter (mapcar #'char-to-string (number-sequence ?a ?z)))
    (let ((addr (concat "1.2" letter)))
      (should (equal "1.2" (autoslip-roam--parse-address addr))))))

(ert-deftest test-edge-customization-nil-heading ()
  "Test behavior when headings are set to nil."
  (test-autoslip-roam--with-temp-dir
    (let* ((child-file (test-autoslip-roam--create-temp-org-file
                        "child.org"
                        "#+title: 1.2a Child Topic\n\n"))
           (parent-node (test-autoslip-roam--create-mock-node
                         "parent-id" "1.2 Parent Topic" "/tmp/parent.org"))
           (autoslip-roam-backlink-heading nil))
      (with-current-buffer (find-file-noselect child-file)
        (autoslip-roam--insert-backlink parent-node)
        (goto-char (point-min))
        ;; Should not have a heading
        (should (not (search-forward "* Parent Note" nil t)))
        ;; But should have the link
        (goto-char (point-min))
        (should (search-forward "[[id:parent-id]" nil t))
        (kill-buffer)))))

;;; ============================================================================
;;; Performance Tests (Optional - can be slow)
;;; ============================================================================

(ert-deftest test-perf-many-nodes-lookup ()
  "Test performance with many nodes (should complete quickly)."
  :tags '(:perf)
  (let* ((nodes (cl-loop for i from 1 to 1000
                         collect (test-autoslip-roam--create-mock-node
                                  (format "id%d" i)
                                  (format "1.%d Topic %d" i i)
                                  (format "/tmp/1-%d.org" i)))))
    (test-autoslip-roam--with-mock-nodes nodes
      (let ((start-time (float-time)))
        (autoslip-roam--find-parent-node "1.500")
        (let ((elapsed (- (float-time) start-time)))
          ;; Should complete in under 1 second
          (should (< elapsed 1.0)))))))

(ert-deftest test-perf-validation-batch ()
  "Test validation performance on many addresses."
  :tags '(:perf)
  (let ((addresses '("1" "1.2" "1.2a" "1.2a3" "1.2a3b" "1.2a3b4"
                     "1.13" "1.13aa" "1.13aa5" "42.99zz15abc")))
    (let ((start-time (float-time)))
      (dotimes (_ 1000)
        (dolist (addr addresses)
          (autoslip-roam-validate-address addr)))
      (let ((elapsed (- (float-time) start-time)))
        ;; 10000 validations should complete in under 2 seconds
        (should (< elapsed 2.0))))))

;;; ============================================================================
;;; Unit Tests: Address depth and comparison
;;; ============================================================================

(ert-deftest test-address-depth-root ()
  "Root addresses have depth 0, whether canonical or legacy bare."
  (should (equal 0 (autoslip-roam--address-depth "1.")))
  (should (equal 0 (autoslip-roam--address-depth "42.")))
  (should (equal 0 (autoslip-roam--address-depth "1")))
  (should (equal 0 (autoslip-roam--address-depth "42"))))

(ert-deftest test-address-depth-increments ()
  "Each parent step adds one to the depth."
  (should (equal 1 (autoslip-roam--address-depth "1.2")))
  (should (equal 2 (autoslip-roam--address-depth "1.2a")))
  (should (equal 3 (autoslip-roam--address-depth "1.2a3")))
  (should (equal 4 (autoslip-roam--address-depth "1.2a3b"))))

(ert-deftest test-address-tokens-shape ()
  "Address tokenization separates numbers and letter groups.
Trailing periods are absorbed because dots never appear in tokens."
  (should (equal '(1) (autoslip-roam--address-tokens "1.")))
  (should (equal '(1) (autoslip-roam--address-tokens "1")))
  (should (equal '(1 13) (autoslip-roam--address-tokens "1.13")))
  (should (equal '(1 13 "a") (autoslip-roam--address-tokens "1.13a")))
  (should (equal '(1 2 "a" 3 "b")
                 (autoslip-roam--address-tokens "1.2a3b"))))

(ert-deftest test-compare-addresses-ordering ()
  "Address comparison places 1 < 1.1 < 1.1a < 1.2 < 2."
  (should (autoslip-roam--compare-addresses "1" "1.1"))
  (should (autoslip-roam--compare-addresses "1.1" "1.1a"))
  (should (autoslip-roam--compare-addresses "1.1a" "1.1a1"))
  (should (autoslip-roam--compare-addresses "1.1a1" "1.1b"))
  (should (autoslip-roam--compare-addresses "1.1b" "1.2"))
  (should (autoslip-roam--compare-addresses "1.2" "2"))
  ;; Symmetry: reverse should be false
  (should-not (autoslip-roam--compare-addresses "1.2" "1.1")))

(ert-deftest test-compare-addresses-numeric-order ()
  "Numeric segments sort numerically, not lexicographically."
  (should (autoslip-roam--compare-addresses "1.2" "1.13"))
  (should (autoslip-roam--compare-addresses "1.9" "1.10")))

;;; ============================================================================
;;; Unit Tests: Children-of lookup
;;; ============================================================================

(ert-deftest test-children-nodes-of-direct ()
  "`--children-nodes-of' only returns direct children, not grandchildren.
The root lookup uses the canonical form \"1.\" with trailing period."
  (let* ((c1 (test-autoslip-roam--create-mock-node
              "id-1-1" "1.1 First" "/tmp/1-1.org"))
         (c2 (test-autoslip-roam--create-mock-node
              "id-1-2" "1.2 Second" "/tmp/1-2.org"))
         (gc (test-autoslip-roam--create-mock-node
              "id-1-1-a" "1.1a Grandchild" "/tmp/1-1a.org")))
    (test-autoslip-roam--with-mock-nodes (list c1 c2 gc)
      (let ((children (autoslip-roam--children-nodes-of "1.")))
        (should (equal 2 (length children)))
        (should (cl-every (lambda (n)
                            (member (org-roam-node-id n) '("id-1-1" "id-1-2")))
                          children))))))

(ert-deftest test-children-nodes-of-none ()
  "Nodes with no children yield the empty list."
  (let ((leaf (test-autoslip-roam--create-mock-node
               "id-leaf" "1.1a Leaf" "/tmp/leaf.org")))
    (test-autoslip-roam--with-mock-nodes (list leaf)
      (should (equal nil (autoslip-roam--children-nodes-of "1.1a"))))))

;;; ============================================================================
;;; Unit Tests: File-rename computation for reparent
;;; ============================================================================

(ert-deftest test-compute-renamed-file-literal ()
  "Literal folgezettel in basename is substituted."
  (should (equal "/tmp/1.2b_topic.org"
                 (autoslip-roam--compute-renamed-file
                  "/tmp/1.2a_topic.org" "1.2a" "1.2b"))))

(ert-deftest test-compute-renamed-file-underscore-slug ()
  "Underscore-slugged address is substituted in the same style."
  (should (equal "/tmp/20260101-1_2b_topic.org"
                 (autoslip-roam--compute-renamed-file
                  "/tmp/20260101-1_2a_topic.org" "1.2a" "1.2b"))))

(ert-deftest test-compute-renamed-file-no-match ()
  "No substitution yields nil."
  (should (equal nil
                 (autoslip-roam--compute-renamed-file
                  "/tmp/unrelated.org" "1.2a" "1.2b"))))

(ert-deftest test-compute-renamed-file-same-addr ()
  "When old and new addresses match, no rename is produced."
  (should (equal nil
                 (autoslip-roam--compute-renamed-file
                  "/tmp/1.2a_topic.org" "1.2a" "1.2a"))))

(ert-deftest test-compute-renamed-file-to-root ()
  "The period of a root address does not double the separator."
  (should (equal "/tmp/4_topic.org"
                 (autoslip-roam--compute-renamed-file
                  "/tmp/1_2_topic.org" "1.2" "4."))))

(ert-deftest test-compute-renamed-file-from-root ()
  "The file of a root is renamed in every common style of file name."
  (pcase-dolist (`(,old-name ,new ,new-name)
                 '(("1_topic.org" "3.1" "3_1_topic.org")
                   ("1-topic.org" "3.1" "3-1-topic.org")
                   ("1_topic.org" "3." "3_topic.org")
                   ("1 topic.org" "3.1" "3.1 topic.org")
                   ("1. topic.org" "3.1" "3.1 topic.org")
                   ("1. topic.org" "3." "3. topic.org")
                   ("1.org" "3." "3.org")
                   ("20260101120000-1_topic.org" "3.1a"
                    "20260101120000-3_1a_topic.org")))
    (should (equal (concat "/tmp/" new-name)
                   (autoslip-roam--compute-renamed-file
                    (concat "/tmp/" old-name) "1." new)))))

(ert-deftest test-compute-renamed-file-from-root-other-number ()
  "A number that is not the address of the root is left alone."
  (dolist (name '("topic_1.org" "2026-1-5-topic.org" "11_topic.org"
                  "1a_topic.org"))
    (should-not (autoslip-roam--compute-renamed-file
                 (concat "/tmp/" name) "1." "3.1"))))

;;; ============================================================================
;;; Unit Tests: New addresses of the descendants in a reparent
;;; ============================================================================

(ert-deftest test-rebase-descendant-same-kind ()
  "The rest of the address is kept when the new parent takes the same kind."
  (pcase-dolist (`(,address ,old ,new ,expected)
                 '(("1.2a3b" "1.2a" "1.4c" "1.4c3b")
                   ("1.2aa3" "1.2" "2.7" "2.7aa3")
                   ("1.2b" "1." "3." "3.2b")
                   ("1.2b" "1." "3.1a" "3.1a2b")
                   ("1.2a3b" "1.2a" "4." "4.3b")))
    (should (equal expected
                   (autoslip-roam--rebase-descendant address old new)))))

(ert-deftest test-rebase-descendant-other-kind ()
  "Numbers and letters are exchanged when the new parent needs the other kind."
  (pcase-dolist (`(,address ,old ,new ,expected)
                 '(("1.2" "1." "3.1" "3.1b")
                   ("1.2c4" "1." "3.1" "3.1b3d")
                   ("1.2a" "1.2" "4." "4.1")
                   ("1.2a3" "1.2" "4." "4.1c")
                   ("1.2b" "1.2" "3.1a" "3.1a2")
                   ("1.2a3" "1.2a" "3.1" "3.1c")
                   ("1.28" "1." "3.1" "3.1ab")
                   ("1.2ab" "1.2" "4." "4.28")))
    (should (equal expected
                   (autoslip-roam--rebase-descendant address old new)))
    (should (autoslip-roam-validate-address expected))))

(ert-deftest test-rebase-descendant-zero ()
  "The number 0 has no letter, so the move is refused."
  (should-error (autoslip-roam--rebase-descendant "1.0" "1." "3.1")
                :type 'user-error))

(ert-deftest test-letters-and-numbers-are-inverse ()
  "Converting a number to letters and back gives the same number."
  (dolist (number '(1 26 27 52 53 702 703))
    (should (equal number
                   (autoslip-roam--letters-to-number
                    (autoslip-roam--number-to-letters number))))))

(ert-deftest test-retitle ()
  "The address at the start of a title is replaced, also a bare root."
  (should (equal "3.1 Topic" (autoslip-roam--retitle "1. Topic" "1." "3.1")))
  (should (equal "3.1 Topic" (autoslip-roam--retitle "1 Topic" "1." "3.1")))
  (should (equal "4. Topic" (autoslip-roam--retitle "1.2 Topic" "1.2" "4.")))
  (should (equal "Topic 1.2" (autoslip-roam--retitle "Topic 1.2" "1.2" "4."))))

;;; ============================================================================
;;; Integration Tests: Reparenting with a real org-roam database
;;; ============================================================================

(defmacro test-autoslip-roam--with-vault (titles &rest body)
  "Execute BODY in a temporary vault with one note for each of TITLES.
The ID of a note is \"id-\" and its address without the final period."
  (declare (indent 1))
  `(test-autoslip-roam--with-temp-dir
     (let* ((org-roam-directory
             (file-name-as-directory
              (file-truename test-autoslip-roam--temp-dir)))
            (org-roam-db-location
             (expand-file-name "test.db" org-roam-directory))
            (org-id-locations-file
             (expand-file-name ".org-id-locations" org-roam-directory))
            (org-id-track-globally nil)
            (create-lockfiles nil)
            (make-backup-files nil)
            (inhibit-message t))
       (unwind-protect
           (progn
             (dolist (title ,titles)
               (string-match "\\`\\([0-9a-z.]*[0-9a-z]\\)" title)
               (test-autoslip-roam--create-temp-org-file
                (concat (replace-regexp-in-string "[^0-9a-z]+" "_" (downcase title))
                        ".org")
                (format ":PROPERTIES:\n:ID: id-%s\n:END:\n#+title: %s\n"
                        (match-string 1 title) title)))
             (org-roam-db-sync)
             ,@body)
         (dolist (buffer (buffer-list))
           (let ((file (buffer-file-name buffer)))
             (when (and file (string-prefix-p org-roam-directory file))
               (with-current-buffer buffer (set-buffer-modified-p nil))
               (kill-buffer buffer))))
         (org-roam-db--close)))))

(defun test-autoslip-roam--titles ()
  "Return the sorted titles of the notes in the database."
  (sort (mapcar #'org-roam-node-title (org-roam-node-list)) #'string<))

(defun test-autoslip-roam--reparent (command id address)
  "Call the reparent COMMAND with ADDRESS in the note with ID."
  (with-current-buffer
      (find-file-noselect (org-roam-node-file (org-roam-node-from-id id)))
    (goto-char (point-min))
    (funcall command address)))

(defconst test-autoslip-roam--vault-titles
  '("1. Root" "1.2 Topic" "1.2a Leaf" "1.2a3 Twig" "3 Other" "3.1 Sub")
  "Titles of the notes in the reparent tests.")

(ert-deftest test-reparent-keeps-notes-after-sync ()
  "Renamed notes stay in the database when it is synchronized again."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (test-autoslip-roam--reparent #'autoslip-roam-reparent "id-1.2a3" "3.1a")
    (let ((expected '("1. Root" "1.2 Topic" "1.2a Leaf" "3 Other" "3.1 Sub"
                      "3.1a Twig")))
      (should (equal expected (test-autoslip-roam--titles)))
      (org-roam-db-sync)
      (should (equal expected (test-autoslip-roam--titles))))))

(ert-deftest test-reparent-subtree-keeps-notes-after-sync ()
  "A moved subtree stays in the database, with and without autosync."
  (dolist (autosync '(nil t))
    (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
      (unwind-protect
          (let ((expected '("1. Root" "3 Other" "3.1 Sub" "3.4 Topic"
                            "3.4a Leaf" "3.4a3 Twig")))
            (when autosync (org-roam-db-autosync-mode 1))
            (test-autoslip-roam--reparent
             #'autoslip-roam-reparent-subtree "id-1.2" "3.4")
            (org-roam-db-sync)
            (should (equal expected (test-autoslip-roam--titles)))
            ;; The database names only files that exist, each one once.
            (let ((files (mapcar #'car (org-roam-db-query
                                        [:select file :from files]))))
              (should (equal (length expected) (length files)))
              (should (seq-every-p #'file-exists-p files))))
        (when autosync (org-roam-db-autosync-mode -1))))))

(ert-deftest test-reparent-subtree-root-to-topic ()
  "Below a topic the numbered children of a root become lettered children."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (test-autoslip-roam--reparent
     #'autoslip-roam-reparent-subtree "id-1" "3.2")
    (org-roam-db-sync)
    (should (equal '("3 Other" "3.1 Sub" "3.2 Root" "3.2b Topic" "3.2b1 Leaf"
                     "3.2b1c Twig")
                   (test-autoslip-roam--titles)))))

(ert-deftest test-reparent-subtree-bare-root ()
  "A root titled with the legacy bare number moves with its children."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (test-autoslip-roam--reparent
     #'autoslip-roam-reparent-subtree "id-3" "1.5")
    (org-roam-db-sync)
    (should (equal '("1. Root" "1.2 Topic" "1.2a Leaf" "1.2a3 Twig"
                     "1.5 Other" "1.5a Sub")
                   (test-autoslip-roam--titles)))))

(ert-deftest test-reparent-subtree-topic-to-root ()
  "A bare number is accepted for a root, and its children become numbers."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (test-autoslip-roam--reparent
     #'autoslip-roam-reparent-subtree "id-1.2" "4")
    (org-roam-db-sync)
    (should (equal '("1. Root" "3 Other" "3.1 Sub" "4. Topic" "4.1 Leaf"
                     "4.1c Twig")
                   (test-autoslip-roam--titles)))
    (should (file-exists-p (expand-file-name "4_topic.org" org-roam-directory)))))

(defun test-autoslip-roam--file-text (name)
  "Return the text of the file NAME in the vault."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name org-roam-directory))
    (buffer-string)))

(ert-deftest test-reparent-renames-root-file ()
  "Moving a root renames its file, and the old file is gone."
  (dolist (command '(autoslip-roam-reparent autoslip-roam-reparent-subtree))
    (test-autoslip-roam--with-vault '("1. Root" "3 Other")
      (test-autoslip-roam--reparent command "id-1" "3.1")
      (org-roam-db-sync)
      (should (equal '("3_1_root.org" "3_other.org")
                     (directory-files org-roam-directory nil "\\.org\\'")))
      (should (equal '("3 Other" "3.1 Root") (test-autoslip-roam--titles))))))

(ert-deftest test-reparent-new-parent-link-text ()
  "The link in the new parent shows the new address."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (test-autoslip-roam--reparent #'autoslip-roam-reparent "id-1.2a3" "3.1a")
    (should (string-match-p
             (regexp-quote "[[id:id-1.2a3][3.1a Twig]]")
             (test-autoslip-roam--file-text "3_1_sub.org")))))

(ert-deftest test-reparent-subtree-updates-child-link-text ()
  "Child links between moved notes show the new addresses.
A description that is not the old title of the child is kept, and so is
a link outside the Child Notes section."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (autoslip-roam-repair-links nil t)
    (with-current-buffer
        (find-file-noselect (expand-file-name "1_2a_leaf.org" org-roam-directory))
      (goto-char (point-min))
      (re-search-forward "1\\.2a3 Twig")
      (replace-match "My twig")
      (save-buffer))
    (with-current-buffer
        (find-file-noselect (expand-file-name "1_2_topic.org" org-roam-directory))
      (goto-char (point-max))
      (insert "* Log\n[[id:id-1.2a][1.2a Leaf]]\n")
      (save-buffer))
    (test-autoslip-roam--reparent #'autoslip-roam-reparent-subtree "id-1" "3.2")
    (should (string-match-p (regexp-quote "[[id:id-1][3.2 Root]]")
                            (test-autoslip-roam--file-text "3_other.org")))
    (should (string-match-p (regexp-quote "[[id:id-1.2][3.2b Topic]]")
                            (test-autoslip-roam--file-text "3_2_root.org")))
    (let ((topic (test-autoslip-roam--file-text "3_2b_topic.org")))
      (should (string-match-p (regexp-quote "[[id:id-1.2a][3.2b1 Leaf]]") topic))
      (should (string-match-p (regexp-quote "* Log\n[[id:id-1.2a][1.2a Leaf]]")
                              topic)))
    (should (string-match-p (regexp-quote "[[id:id-1.2a3][My twig]]")
                            (test-autoslip-roam--file-text "3_2b1_leaf.org")))))

(ert-deftest test-reparent-subtree-refuses-collisions ()
  "Nothing changes when two notes would end up with the same address."
  (let ((titles '("1. Root" "1.2 Topic" "3. Other" "3.2 Sub" "3.02 Twin")))
    (test-autoslip-roam--with-vault titles
      ;; 3.2 and 3.02 would both become 1.5b.
      (should-error (test-autoslip-roam--reparent
                     #'autoslip-roam-reparent-subtree "id-3" "1.5")
                    :type 'user-error)
      (org-roam-db-sync)
      (should (equal (sort (copy-sequence titles) #'string<)
                     (test-autoslip-roam--titles))))))

;;; ============================================================================
;;; Integration Tests: Property-drawer link storage
;;; ============================================================================

(ert-deftest test-link-storage-properties-parent ()
  "Parent backlink is written to the FZ_PARENT property when storage is `properties'."
  (test-autoslip-roam--with-temp-dir
    (let* ((child-file (test-autoslip-roam--create-temp-org-file
                        "child.org"
                        "#+title: 1.2a Child Topic\n\nContent.\n"))
           (parent-node (test-autoslip-roam--create-mock-node
                         "parent-id-xyz" "1.2 Parent" "/tmp/parent.org"))
           (autoslip-roam-link-storage 'properties))
      (with-current-buffer (find-file-noselect child-file)
        (autoslip-roam--insert-backlink parent-node)
        (save-buffer)
        (goto-char (point-min))
        (should (re-search-forward "^:FZ_PARENT: parent-id-xyz" nil t))
        ;; No Parent Note heading should appear.
        (goto-char (point-min))
        (should-not (search-forward "* Parent Note" nil t))
        (kill-buffer)))))

(ert-deftest test-link-storage-properties-children ()
  "Forward link adds the child ID to FZ_CHILDREN (and subsequent adds dedupe/append)."
  (test-autoslip-roam--with-temp-dir
    (let* ((parent-file (test-autoslip-roam--create-temp-org-file
                         "parent.org"
                         "#+title: 1.2 Parent\n\nContent.\n"))
           (c1 (test-autoslip-roam--create-mock-node
                "child-1" "1.2a Child A" "/tmp/c1.org"))
           (c2 (test-autoslip-roam--create-mock-node
                "child-2" "1.2b Child B" "/tmp/c2.org"))
           (autoslip-roam-link-storage 'properties))
      (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
        (autoslip-roam--insert-forward-link c1 parent-file)
        (autoslip-roam--insert-forward-link c2 parent-file)
        ;; Inserting c1 again should NOT create a duplicate entry.
        (autoslip-roam--insert-forward-link c1 parent-file)
        (with-current-buffer (find-file-noselect parent-file)
          (goto-char (point-min))
          (should (re-search-forward "^:FZ_CHILDREN: child-1,child-2$" nil t))
          ;; No visible Child Notes heading in this mode.
          (goto-char (point-min))
          (should-not (search-forward "* Child Notes" nil t))
          (kill-buffer))))))

(ert-deftest test-link-storage-headings-unchanged ()
  "Default `headings' storage still writes visible Parent Note / Child Notes."
  (test-autoslip-roam--with-temp-dir
    (let* ((child-file (test-autoslip-roam--create-temp-org-file
                        "child.org"
                        "#+title: 1.2a Child Topic\n\nContent.\n"))
           (parent-node (test-autoslip-roam--create-mock-node
                         "parent-id-def" "1.2 Parent" "/tmp/parent.org"))
           (autoslip-roam-link-storage 'headings))
      (with-current-buffer (find-file-noselect child-file)
        (autoslip-roam--insert-backlink parent-node)
        (goto-char (point-min))
        (should (search-forward "* Parent Note" nil t))
        (should (search-forward "[[id:parent-id-def]" nil t))
        (kill-buffer)))))

;;; ============================================================================
;;; Integration Tests: Reparent
;;; ============================================================================

(ert-deftest test-remove-backlink-heading-removes-section ()
  "`--remove-backlink-heading' deletes the Parent Note heading and its link."
  (test-autoslip-roam--with-temp-dir
    (let* ((file (test-autoslip-roam--create-temp-org-file
                  "note.org"
                  "#+title: 1.2a Child\n\n* Parent Note\n[[id:pid][Parent note]]\n\n* Body\nText.\n")))
      (with-current-buffer (find-file-noselect file)
        (autoslip-roam--remove-backlink-heading)
        (goto-char (point-min))
        (should-not (search-forward "* Parent Note" nil t))
        ;; The Body heading should remain intact.
        (goto-char (point-min))
        (should (search-forward "* Body" nil t))
        (kill-buffer)))))

(ert-deftest test-remove-forward-link-line-specific-id ()
  "`--remove-forward-link-line' removes only the line for the matching child id."
  (test-autoslip-roam--with-temp-dir
    (let* ((file (test-autoslip-roam--create-temp-org-file
                  "parent.org"
                  "#+title: 1.2 Parent\n\n* Child Notes\n[[id:child-a][1.2a A]]\n[[id:child-b][1.2b B]]\n")))
      (with-current-buffer (find-file-noselect file)
        (autoslip-roam--remove-forward-link-line "child-a")
        (goto-char (point-min))
        (should-not (search-forward "[[id:child-a]" nil t))
        (goto-char (point-min))
        (should (search-forward "[[id:child-b]" nil t))
        (kill-buffer)))))

(ert-deftest test-replace-title-keyword-preserves-text ()
  "Rewriting the #+title line keeps other content intact."
  (test-autoslip-roam--with-temp-dir
    (let ((file (test-autoslip-roam--create-temp-org-file
                 "note.org"
                 "#+title: 1.2a Old Heading\n\nBody text.\n")))
      (with-current-buffer (find-file-noselect file)
        (autoslip-roam--replace-title-keyword "1.2b Old Heading")
        (goto-char (point-min))
        (should (search-forward "#+title: 1.2b Old Heading" nil t))
        (goto-char (point-min))
        (should (search-forward "Body text." nil t))
        (kill-buffer)))))

;;; ============================================================================
;;; Integration Tests: Tree buffer
;;; ============================================================================

(ert-deftest test-show-tree-orders-nodes ()
  "`show-tree' renders all indexed nodes in hierarchical order."
  (let* ((n1   (test-autoslip-roam--create-mock-node
                "id-1"    "1 Root"      "/tmp/1.org"))
         (n11  (test-autoslip-roam--create-mock-node
                "id-1-1"  "1.1 Sub"     "/tmp/1-1.org"))
         (n11a (test-autoslip-roam--create-mock-node
                "id-1-1a" "1.1a Branch" "/tmp/1-1a.org"))
         (n12  (test-autoslip-roam--create-mock-node
                "id-1-2"  "1.2 Other"   "/tmp/1-2.org"))
         (nodes (list n12 n11a n1 n11)))
    (test-autoslip-roam--with-mock-nodes nodes
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'switch-to-buffer-other-window)
                 (lambda (buf) buf)))
        (unwind-protect
            (progn
              (autoslip-roam-show-tree)
              (with-current-buffer autoslip-roam-tree-buffer-name
                (let ((text (buffer-string)))
                  (should (string-match-p "1 Root" text))
                  (should (string-match-p "1\\.1 Sub" text))
                  (should (string-match-p "1\\.1a Branch" text))
                  (should (string-match-p "1\\.2 Other" text))
                  ;; Check that the root appears before sub which appears before branch.
                  (let ((p-root   (string-match "1 Root" text))
                        (p-sub    (string-match "1\\.1 Sub" text))
                        (p-branch (string-match "1\\.1a Branch" text))
                        (p-other  (string-match "1\\.2 Other" text)))
                    (should (< p-root p-sub))
                    (should (< p-sub p-branch))
                    (should (< p-branch p-other))))))
          (when (get-buffer autoslip-roam-tree-buffer-name)
            (kill-buffer autoslip-roam-tree-buffer-name)))))))

(ert-deftest test-show-tree-empty-vault ()
  "`show-tree' renders a friendly message when there are no indexed nodes."
  (test-autoslip-roam--with-mock-nodes '()
    (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
              ((symbol-function 'switch-to-buffer-other-window)
               (lambda (buf) buf)))
      (unwind-protect
          (progn
            (autoslip-roam-show-tree)
            (with-current-buffer autoslip-roam-tree-buffer-name
              (should (string-match-p "No folgezettel-indexed notes found"
                                      (buffer-string)))))
        (when (get-buffer autoslip-roam-tree-buffer-name)
          (kill-buffer autoslip-roam-tree-buffer-name))))))

;;; ============================================================================
;;; Integration Tests: goto-parent and list-children
;;; ============================================================================

(ert-deftest test-goto-parent-errors-on-root ()
  "`goto-parent' errors when the current note has no parent."
  (let ((root (test-autoslip-roam--create-mock-node
               "id-root" "1 Root" "/tmp/1.org")))
    (test-autoslip-roam--with-mock-nodes (list root)
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () root)))
        (should-error (autoslip-roam-goto-parent)
                      :type 'user-error)))))

(ert-deftest test-goto-parent-visits-parent ()
  "`goto-parent' calls `org-roam-node-visit' on the parent node."
  (let* ((parent (test-autoslip-roam--create-mock-node
                  "id-1" "1 Root" "/tmp/1.org"))
         (child  (test-autoslip-roam--create-mock-node
                  "id-1-1" "1.1 Child" "/tmp/1-1.org"))
         (visited nil))
    (test-autoslip-roam--with-mock-nodes (list parent child)
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () child))
                ((symbol-function 'org-roam-node-visit)
                 (lambda (n) (setq visited n))))
        (autoslip-roam-goto-parent)
        (should visited)
        (should (equal "id-1" (org-roam-node-id visited)))))))

(ert-deftest test-list-children-visits-selection ()
  "`list-children' prompts, then visits the chosen child node."
  (let* ((parent (test-autoslip-roam--create-mock-node
                  "id-p" "1 Root" "/tmp/1.org"))
         (c1 (test-autoslip-roam--create-mock-node
              "id-c1" "1.1 First" "/tmp/1-1.org"))
         (c2 (test-autoslip-roam--create-mock-node
              "id-c2" "1.2 Second" "/tmp/1-2.org"))
         (visited nil))
    (test-autoslip-roam--with-mock-nodes (list parent c1 c2)
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () parent))
                ((symbol-function 'completing-read)
                 (lambda (&rest _) "1.2 Second"))
                ((symbol-function 'org-roam-node-visit)
                 (lambda (n) (setq visited n))))
        (autoslip-roam-list-children)
        (should visited)
        (should (equal "id-c2" (org-roam-node-id visited)))))))

;;; ============================================================================
;;; Chain of Thought
;;; ============================================================================

(ert-deftest test-ancestor-addresses-root ()
  "A root address has a single-element chain."
  (should (equal (autoslip-roam--ancestor-addresses "1")
                 '("1"))))

(ert-deftest test-ancestor-addresses-chain ()
  "A deep address produces the full chain from root to leaf.
The root is reported in canonical form with a trailing period."
  (should (equal (autoslip-roam--ancestor-addresses "1.2a3b")
                 '("1." "1.2" "1.2a" "1.2a3" "1.2a3b"))))

(ert-deftest test-ancestor-addresses-nil ()
  "A nil or empty address returns nil."
  (should (null (autoslip-roam--ancestor-addresses nil)))
  (should (null (autoslip-roam--ancestor-addresses ""))))

(ert-deftest test-chain-triples-resolves-nodes ()
  "`--chain-triples' walks the chain and resolves each address to a node.
The legacy bare-integer root title (\"1 Root\") canonicalizes to \"1.\"."
  (let* ((n1   (test-autoslip-roam--create-mock-node
                "id-1" "1 Root" "/tmp/1.org"))
         (n12  (test-autoslip-roam--create-mock-node
                "id-12" "1.2 Middle" "/tmp/1-2.org"))
         (n12a (test-autoslip-roam--create-mock-node
                "id-12a" "1.2a Leaf" "/tmp/1-2a.org")))
    (test-autoslip-roam--with-mock-nodes (list n1 n12 n12a)
      (let ((chain (autoslip-roam--chain-triples "1.2a")))
        (should (equal 3 (length chain)))
        (should (equal '("1." "1 Root" "id-1") (nth 0 chain)))
        (should (equal '("1.2" "1.2 Middle" "id-12") (nth 1 chain)))
        (should (equal '("1.2a" "1.2a Leaf" "id-12a") (nth 2 chain)))))))

(ert-deftest test-chain-triples-missing-ancestor ()
  "When an ancestor has no note, its title falls back to the address."
  (let* ((n1   (test-autoslip-roam--create-mock-node
                "id-1" "1 Root" "/tmp/1.org"))
         (n12a (test-autoslip-roam--create-mock-node
                "id-12a" "1.2a Orphaned" "/tmp/1-2a.org")))
    (test-autoslip-roam--with-mock-nodes (list n1 n12a)
      (let ((chain (autoslip-roam--chain-triples "1.2a")))
        (should (equal 3 (length chain)))
        ;; Middle entry for "1.2" has no node.
        (should (equal '("1.2" "1.2" nil) (nth 1 chain)))
        (should (equal "id-12a" (nth 2 (nth 2 chain))))))))

(ert-deftest test-chain-as-org-list-format ()
  "The org-list renderer indents by depth and uses `id:' links."
  (let ((chain '(("1"   "Root title"   "id-1")
                 ("1.2" "Middle title" "id-12")
                 ("1.2a" "Leaf title"  "id-12a"))))
    (let ((text (autoslip-roam--chain-as-org-list chain nil)))
      (should (string-match-p "^- \\[\\[id:id-1\\]\\[Root title\\]\\]$" text))
      (should (string-match-p "^  - \\[\\[id:id-12\\]\\[Middle title\\]\\]$" text))
      (should (string-match-p "^    - \\[\\[id:id-12a\\]\\[Leaf title\\]\\]$" text)))))

(ert-deftest test-chain-as-org-list-heading ()
  "When a heading is provided, it is emitted as a second-level heading."
  (let* ((chain '(("1" "Root" "id-1")))
         (text (autoslip-roam--chain-as-org-list chain "Chain of Thought")))
    (should (string-match-p "\\`\\*\\* Chain of Thought\n" text))))

(ert-deftest test-chain-as-org-list-missing-node ()
  "An entry with no id is rendered as plain text."
  (let* ((chain '(("1" "1" nil)))
         (text (autoslip-roam--chain-as-org-list chain nil)))
    (should (string-match-p "^- 1 (no note)$" text))))

(ert-deftest test-show-chain-of-thought-renders-buffer ()
  "`show-chain-of-thought' fills the chain buffer with one line per ancestor."
  (let* ((n1   (test-autoslip-roam--create-mock-node
                "id-1" "1 Root" "/tmp/1.org"))
         (n12  (test-autoslip-roam--create-mock-node
                "id-12" "1.2 Middle" "/tmp/1-2.org"))
         (leaf (test-autoslip-roam--create-mock-node
                "id-12a" "1.2a Leaf" "/tmp/1-2a.org")))
    (test-autoslip-roam--with-mock-nodes (list n1 n12 leaf)
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () leaf))
                ((symbol-function 'switch-to-buffer-other-window) #'ignore))
        (unwind-protect
            (progn
              (autoslip-roam-show-chain-of-thought)
              (with-current-buffer autoslip-roam-chain-buffer-name
                (let ((text (buffer-string)))
                  (should (string-match-p "Chain of Thought: 1.2a" text))
                  (should (string-match-p "1 Root" text))
                  (should (string-match-p "1.2 Middle" text))
                  (should (string-match-p "1.2a Leaf" text)))
                (should (equal 3 (length autoslip-roam--chain-data)))))
          (when (get-buffer autoslip-roam-chain-buffer-name)
            (kill-buffer autoslip-roam-chain-buffer-name)))))))

(ert-deftest test-insert-chain-of-thought-writes-list ()
  "`insert-chain-of-thought' inserts an org list at point in the current note."
  (let* ((n1   (test-autoslip-roam--create-mock-node
                "id-1" "1 Root" "/tmp/1.org"))
         (n12  (test-autoslip-roam--create-mock-node
                "id-12" "1.2 Middle" "/tmp/1-2.org"))
         (leaf (test-autoslip-roam--create-mock-node
                "id-12a" "1.2a Leaf" "/tmp/1-2a.org")))
    (test-autoslip-roam--with-mock-nodes (list n1 n12 leaf)
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () leaf)))
        (with-temp-buffer
          (let ((autoslip-roam-chain-heading "Chain of Thought"))
            (autoslip-roam-insert-chain-of-thought))
          (let ((text (buffer-string)))
            (should (string-match-p "^\\*\\* Chain of Thought$" text))
            (should (string-match-p "\\[\\[id:id-1\\]\\[1 Root\\]\\]" text))
            (should (string-match-p "\\[\\[id:id-12\\]\\[1.2 Middle\\]\\]" text))
            (should (string-match-p "\\[\\[id:id-12a\\]\\[1.2a Leaf\\]\\]" text))))))))

(ert-deftest test-crosslink-ids-in-buffer-returns-ids ()
  "The crosslink parser returns every id listed under the crosslink heading."
  (with-temp-buffer
    (insert "#+title: 1.2 Some note\n\n"
            "* Cross References\n"
            "[[id:aaa][First]]\n"
            "[[id:bbb][Second]]\n"
            "* Parent Note\n"
            "[[id:ccc][Unrelated]]\n")
    (let ((autoslip-roam-crosslink-heading "Cross References"))
      (should (equal '("aaa" "bbb")
                     (autoslip-roam--crosslink-ids-in-buffer))))))

(ert-deftest test-crosslink-ids-dedupes ()
  "Duplicate ids under the heading are returned once."
  (with-temp-buffer
    (insert "* Cross References\n"
            "[[id:aaa][A]]\n"
            "[[id:aaa][A again]]\n"
            "[[id:bbb][B]]\n")
    (let ((autoslip-roam-crosslink-heading "Cross References"))
      (should (equal '("aaa" "bbb")
                     (autoslip-roam--crosslink-ids-in-buffer))))))

(ert-deftest test-crosslink-ids-none-when-heading-absent ()
  "If the crosslink heading is not in the buffer, no ids are returned."
  (with-temp-buffer
    (insert "#+title: something\n\n* Parent Note\n[[id:aaa][x]]\n")
    (let ((autoslip-roam-crosslink-heading "Cross References"))
      (should (null (autoslip-roam--crosslink-ids-in-buffer))))))

(ert-deftest test-show-crosslinked-chains-renders-chains ()
  "`show-crosslinked-chains' fills the buffer with one chain per crosslink."
  (let* ((n1     (test-autoslip-roam--create-mock-node
                  "id-1" "1 Root" "/tmp/1.org"))
         (n12    (test-autoslip-roam--create-mock-node
                  "id-12" "1.2 Middle" "/tmp/1-2.org"))
         (n3     (test-autoslip-roam--create-mock-node
                  "id-3" "3 Other root" "/tmp/3.org"))
         (source (test-autoslip-roam--create-mock-node
                  "id-s" "2 Source" "/tmp/2.org"))
         (nodes (list n1 n12 n3 source)))
    (test-autoslip-roam--with-mock-nodes nodes
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () source))
                ((symbol-function 'org-roam-node-from-id)
                 (lambda (id)
                   (seq-find (lambda (n) (equal id (org-roam-node-id n)))
                             nodes)))
                ((symbol-function 'switch-to-buffer-other-window) #'ignore))
        (with-temp-buffer
          (insert "#+title: 2 Source\n\n* Cross References\n"
                  "[[id:id-12][Middle]]\n"
                  "[[id:id-3][Other root]]\n")
          (unwind-protect
              (progn
                (autoslip-roam-show-crosslinked-chains)
                (with-current-buffer
                    autoslip-roam-crosslinked-chains-buffer-name
                  (let ((text (buffer-string)))
                    (should (string-match-p "Cross-linked Chains" text))
                    (should (string-match-p "1 Root" text))
                    (should (string-match-p "1.2 Middle" text))
                    (should (string-match-p "3 Other root" text)))
                  (should (equal 2 (length autoslip-roam--chain-crosslinks)))))
            (when (get-buffer
                   autoslip-roam-crosslinked-chains-buffer-name)
              (kill-buffer
               autoslip-roam-crosslinked-chains-buffer-name))))))))

(ert-deftest test-chain-refresh-keeps-the-view ()
  "Refreshing the cross-linked chains shows them again, even when empty.
The plain chain of thought must not be opened instead."
  (let ((source (test-autoslip-roam--create-mock-node
                 "id-s" "2. Source" "/tmp/2.org"))
        (target (test-autoslip-roam--create-mock-node
                 "id-1" "1. Target" "/tmp/1.org")))
    (test-autoslip-roam--with-mock-nodes (list source target)
      (cl-letf (((symbol-function 'autoslip-roam--maybe-sync-db) #'ignore)
                ((symbol-function 'org-roam-node-at-point) (lambda () source))
                ((symbol-function 'org-roam-node-from-id) (lambda (_id) target))
                ((symbol-function 'switch-to-buffer-other-window) #'ignore))
        (with-temp-buffer
          (insert "#+title: 2. Source\n\n* Cross References\n")
          (unwind-protect
              (progn
                (autoslip-roam-show-crosslinked-chains)
                (insert "[[id:id-1][Target]]\n")
                (dotimes (_ 2)
                  (with-current-buffer
                      autoslip-roam-crosslinked-chains-buffer-name
                    (autoslip-roam-chain-refresh)
                    (should (equal 1 (length autoslip-roam--chain-crosslinks)))))
                (should-not (get-buffer autoslip-roam-chain-buffer-name))
                (autoslip-roam-show-chain-of-thought)
                (with-current-buffer autoslip-roam-chain-buffer-name
                  (autoslip-roam-chain-refresh)
                  (should (equal 1 (length autoslip-roam--chain-data)))))
            (dolist (name (list autoslip-roam-chain-buffer-name
                                autoslip-roam-crosslinked-chains-buffer-name))
              (when (get-buffer name) (kill-buffer name)))))))))

;;; ============================================================================
;;; Test Runner Helper
;;; ============================================================================

(defun test-autoslip-roam-run-all ()
  "Run all autoslip-roam tests."
  (interactive)
  (ert-run-tests-interactively "^test-"))

(defun test-autoslip-roam-run-unit ()
  "Run only unit tests (fast)."
  (interactive)
  (ert-run-tests-interactively "^test-\\(parse\\|extract\\|next-letter\\|validate\\|suggest\\|find\\|index\\)"))

(defun test-autoslip-roam-run-integration ()
  "Run only integration tests."
  (interactive)
  (ert-run-tests-interactively "^test-\\(insert\\|bidirectional\\|mode\\)"))

;;; ============================================================================
;;; Unit Tests: autoslip-roam-create-child and the new-node fallback
;;; ============================================================================

(ert-deftest test-create-child-parent-without-address ()
  "A parent without a folgezettel address signals a `user-error'."
  (let ((parent (test-autoslip-roam--create-mock-node "p" "No address" "/tmp/p.org")))
    (should-error (autoslip-roam-create-child parent "Child")
                  :type 'user-error)))

(ert-deftest test-create-child-duplicate-address ()
  "An address that is already in use signals a `user-error'."
  (let* ((parent (test-autoslip-roam--create-mock-node "p" "1.2 Parent" "/tmp/p.org"))
         (child (test-autoslip-roam--create-mock-node "c" "1.2a Child" "/tmp/c.org")))
    (test-autoslip-roam--with-mock-nodes (list parent child)
      (should-error (autoslip-roam-create-child parent "Other" "1.2a")
                    :type 'user-error))))

(ert-deftest test-create-child-invalid-address ()
  "An address that is not a child of the parent signals a `user-error'."
  (let ((parent (test-autoslip-roam--create-mock-node "p" "1.2 Parent" "/tmp/p.org")))
    (test-autoslip-roam--with-mock-nodes (list parent)
      (should-error (autoslip-roam-create-child parent "Other" "3.4a")
                    :type 'user-error))))

(ert-deftest test-create-child-starts-capture-with-full-title ()
  "The capture receives the address and the title, and the parent is stored."
  (let ((parent (test-autoslip-roam--create-mock-node "p" "1.2 Parent" "/tmp/p.org"))
        (autoslip-roam--pending-parent-node nil)
        (autoslip-roam--pending-child-title nil)
        captured)
    (test-autoslip-roam--with-mock-nodes (list parent)
      (cl-letf (((symbol-function 'org-roam-capture-)
                 (lambda (&rest args)
                   (setq captured (org-roam-node-title (plist-get args :node))))))
        (should-not (autoslip-roam-create-child parent "Child"))
        (should (equal captured "1.2a Child"))
        (should (eq autoslip-roam--pending-parent-node parent))
        (should (equal autoslip-roam--pending-child-title "1.2a Child"))))))

(ert-deftest test-node-at-point-or-buffer-falls-back-to-buffer ()
  "A note that the database does not know yet is built from the buffer."
  (with-temp-buffer
    (org-mode)
    (insert ":PROPERTIES:\n:ID:       new-id\n:END:\n#+title: 1.2a New note\n")
    (cl-letf (((symbol-function 'org-roam-node-at-point)
               (lambda (&rest _) (org-roam-node-create :id "new-id"))))
      (let ((node (autoslip-roam--node-at-point-or-buffer)))
        (should (equal (org-roam-node-id node) "new-id"))
        (should (equal (org-roam-node-title node) "1.2a New note"))))))

;;; ============================================================================
;;; Tests: duplicate guard, link repair, and the index backlink
;;; ============================================================================

(defun test-autoslip-roam--count (regexp file)
  "Return the number of matches of REGEXP in FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (how-many regexp (point-min) (point-max))))

(defmacro test-autoslip-roam--with-repair-vault (&rest body)
  "Run BODY in a small vault on disk with some links missing.
The parent 1.2 lists the child 1.2a only.  The child 1.2a links back.
The child 1.2b has no links at all.  The child 1.2c links back, but the
parent does not list it.  The vault also holds two roots, a numbered
note that is not a root, and the index of indices."
  (declare (indent 0))
  `(test-autoslip-roam--with-temp-dir
     (let* ((autoslip-roam-link-storage 'headings)
            (autoslip-roam-sync-db-before-queries nil)
            (root-file (test-autoslip-roam--create-temp-org-file
                        "root.org"
                        ":PROPERTIES:\n:ID:       r1\n:END:\n#+title: 1. Root\n"))
            (root2-file (test-autoslip-roam--create-temp-org-file
                         "root2.org"
                         ":PROPERTIES:\n:ID:       r2\n:END:\n#+title: 2. Second root\n"))
            (bare-file (test-autoslip-roam--create-temp-org-file
                        "bare.org"
                        ":PROPERTIES:\n:ID:       bare\n:END:\n#+title: 001 Not a root\n"))
            (index-file (test-autoslip-roam--create-temp-org-file
                         "index.org"
                         ":PROPERTIES:\n:ID:       idx\n:END:\n#+title: 00.0 Index of indices\n"))
            (parent-file (test-autoslip-roam--create-temp-org-file
                          "parent.org"
                          ":PROPERTIES:\n:ID:       p\n:END:\n#+title: 1.2 Parent\n\n* Parent Note\n[[id:r1][Parent note]]\n\n* Child Notes\n[[id:a][1.2a A]]\n"))
            (a-file (test-autoslip-roam--create-temp-org-file
                     "a.org"
                     ":PROPERTIES:\n:ID:       a\n:END:\n#+title: 1.2a A\n\n* Parent Note\n[[id:p][Parent note]]\n"))
            (b-file (test-autoslip-roam--create-temp-org-file
                     "b.org"
                     ":PROPERTIES:\n:ID:       b\n:END:\n#+title: 1.2b B\n\nBody that mentions [[id:p][the parent]] in passing.\n"))
            (c-file (test-autoslip-roam--create-temp-org-file
                     "c.org"
                     ":PROPERTIES:\n:ID:       c\n:END:\n#+title: 1.2c C\n\n* Parent Note\n[[id:p][Parent note]]\n"))
            (nodes (list
                    (test-autoslip-roam--create-mock-node "r1" "1. Root" root-file)
                    (test-autoslip-roam--create-mock-node "r2" "2. Second root" root2-file)
                    (test-autoslip-roam--create-mock-node "bare" "001 Not a root" bare-file)
                    (test-autoslip-roam--create-mock-node "idx" "00.0 Index of indices" index-file)
                    (test-autoslip-roam--create-mock-node "p" "1.2 Parent" parent-file)
                    (test-autoslip-roam--create-mock-node "a" "1.2a A" a-file)
                    (test-autoslip-roam--create-mock-node "b" "1.2b B" b-file)
                    (test-autoslip-roam--create-mock-node "c" "1.2c C" c-file))))
       (ignore root2-file bare-file index-file a-file)
       (unwind-protect
           (test-autoslip-roam--with-mock-nodes nodes
             (cl-letf (((symbol-function 'org-roam-db-update-file) #'ignore))
               ,@body))
         (dolist (buffer (buffer-list))
           (when (and (buffer-file-name buffer)
                      (string-prefix-p test-autoslip-roam--temp-dir
                                       (buffer-file-name buffer)))
             (with-current-buffer buffer (set-buffer-modified-p nil))
             (kill-buffer buffer)))))))

(ert-deftest test-link-under-heading-is-limited-to-the-section ()
  "A link in another section does not count as a link under the heading."
  (with-temp-buffer
    (insert "#+title: 1.2b B\n\n* Parent Note\n[[id:p][Parent note]]\n\n"
            "* Notes\n[[id:q][Other]]\n")
    (should (autoslip-roam--link-under-heading-p "p" "Parent Note"))
    (should-not (autoslip-roam--link-under-heading-p "q" "Parent Note"))
    (should (autoslip-roam--link-under-heading-p "q" "Notes"))
    (should-not (autoslip-roam--link-under-heading-p "p" "Child Notes"))
    (should (autoslip-roam--link-under-heading-p "q" nil))))

(ert-deftest test-insert-backlink-leaves-existing-link-alone ()
  "Inserting the same parent link twice gives one link."
  (let ((autoslip-roam-link-storage 'headings)
        (parent (test-autoslip-roam--create-mock-node "p" "1.2 Parent" "/tmp/p.org")))
    (with-temp-buffer
      (insert "#+title: 1.2b B\n")
      (autoslip-roam--insert-backlink parent)
      (autoslip-roam--insert-backlink parent)
      (should (= (how-many "\\[\\[id:p\\]" (point-min) (point-max)) 1))
      (should (= (how-many "^\\* Parent Note" (point-min) (point-max)) 1)))))

(ert-deftest test-insert-forward-link-leaves-existing-link-alone ()
  "Inserting the same child link twice gives one link."
  (test-autoslip-roam--with-repair-vault
    (let ((child (test-autoslip-roam--create-mock-node "a" "1.2a A" a-file)))
      (autoslip-roam--insert-forward-link child parent-file)
      (autoslip-roam--insert-forward-link child parent-file)
      (should (= (test-autoslip-roam--count "\\[\\[id:a\\]" parent-file) 1)))))

(ert-deftest test-find-missing-links ()
  "The scan reports the notes with a missing link, in address order."
  (test-autoslip-roam--with-repair-vault
    (let ((missing (autoslip-roam--find-missing-links)))
      (should (equal (mapcar (lambda (item)
                               (list (org-roam-node-id (plist-get item :child))
                                     (plist-get item :backlink)
                                     (plist-get item :forward)))
                             missing)
                     ;; The root links 1.2 as a child nowhere, so 1.2 is
                     ;; reported too.  A link in the body of 1.2b does not
                     ;; count as its parent link.
                     '(("p" nil t) ("b" t t) ("c" nil t)))))))

(ert-deftest test-repair-links-adds-each-missing-link-once ()
  "The repair adds the missing links and a second run adds nothing."
  (test-autoslip-roam--with-repair-vault
    (should (= (autoslip-roam-repair-links nil t) 4))
    (should (= (test-autoslip-roam--count "\\[\\[id:p\\]\\[Parent note\\]\\]" b-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:a\\]" parent-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:b\\]" parent-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:c\\]" parent-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:p\\]" root-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:p\\]" c-file) 1))
    (should-not (autoslip-roam--find-missing-links))
    (should (= (autoslip-roam-repair-links nil t) 0))
    ;; Files that the repair opened are closed again.
    (should-not (find-buffer-visiting b-file))))

(ert-deftest test-repair-links-report-only-changes-nothing ()
  "With REPORT-ONLY the files are left as they were."
  (test-autoslip-roam--with-repair-vault
    (let ((before (with-temp-buffer (insert-file-contents parent-file)
                                    (buffer-string))))
      (cl-letf (((symbol-function 'display-buffer) #'ignore))
        (should (= (length (autoslip-roam-repair-links t)) 3)))
      (should (equal before (with-temp-buffer (insert-file-contents parent-file)
                                              (buffer-string))))
      (with-current-buffer "*Autoslip Repair*"
        (should (string-match-p "^BF  1\\.2b B" (buffer-string)))
        (should (string-match-p "^-F  1\\.2c C" (buffer-string)))))))

(ert-deftest test-repair-links-asks-before-changing ()
  "Answering no to the question leaves the vault unchanged."
  (test-autoslip-roam--with-repair-vault
    (cl-letf (((symbol-function 'display-buffer) #'ignore)
              ((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
      (should (= (autoslip-roam-repair-links) 0))
      (should (= (length (autoslip-roam--find-missing-links)) 3)))))

(ert-deftest test-root-title-p ()
  "Only titles that begin with an integer and a period are root titles."
  (should (autoslip-roam--root-title-p "1. Root"))
  (should (autoslip-roam--root-title-p "20. Bionanotechnology"))
  (should-not (autoslip-roam--root-title-p "001 Not a root"))
  (should-not (autoslip-roam--root-title-p "Untitled 3"))
  (should-not (autoslip-roam--root-title-p "1.2 Parent"))
  (should-not (autoslip-roam--root-title-p "00.0 Index of indices"))
  (should-not (autoslip-roam--root-title-p nil)))

(ert-deftest test-add-backlink-to-index-for-current-root ()
  "The current root gets one link to the index of indices."
  (test-autoslip-roam--with-repair-vault
    (cl-letf (((symbol-function 'org-roam-node-at-point)
               (lambda (&rest _) (car nodes))))
      (should (= (autoslip-roam-add-backlink-from-root-to-00-index) 1))
      (should (= (test-autoslip-roam--count
                  "^\\[\\[id:idx\\]\\[00\\.0 Index of indices\\]\\]$" root-file)
                 1))
      (should (= (test-autoslip-roam--count "^\\* Parent Note" root-file) 1))
      (should (= (autoslip-roam-add-backlink-from-root-to-00-index) 0))
      (should (= (test-autoslip-roam--count "\\[\\[id:idx\\]" root-file) 1)))))

(ert-deftest test-add-backlink-to-index-refuses-a-note-that-is-not-a-root ()
  "A note that is not a root signals a `user-error'."
  (test-autoslip-roam--with-repair-vault
    (cl-letf (((symbol-function 'org-roam-node-at-point)
               (lambda (&rest _) (nth 4 nodes))))
      (should-error (autoslip-roam-add-backlink-from-root-to-00-index) :type 'user-error))
    (cl-letf (((symbol-function 'org-roam-node-at-point)
               (lambda (&rest _) (nth 2 nodes))))
      (should-error (autoslip-roam-add-backlink-from-root-to-00-index) :type 'user-error))))

(ert-deftest test-add-backlink-to-index-for-all-roots ()
  "With ALL-ROOTS every root is linked and other notes are left alone."
  (test-autoslip-roam--with-repair-vault
    (should (= (autoslip-roam-add-backlink-from-root-to-00-index t) 2))
    (should (= (test-autoslip-roam--count "\\[\\[id:idx\\]" root-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:idx\\]" root2-file) 1))
    (should (= (test-autoslip-roam--count "\\[\\[id:idx\\]" bare-file) 0))
    (should (= (test-autoslip-roam--count "\\[\\[id:idx\\]" parent-file) 0))
    (should (= (test-autoslip-roam--count "\\[\\[id:idx\\]" index-file) 0))
    (should (= (autoslip-roam-add-backlink-from-root-to-00-index t) 0))))

(ert-deftest test-add-backlink-to-index-needs-the-index-note ()
  "A missing index note signals a `user-error'."
  (test-autoslip-roam--with-repair-vault
    (let ((autoslip-roam-index-address "99.9"))
      (should-error (autoslip-roam-add-backlink-from-root-to-00-index t)
                    :type 'user-error))))

(ert-deftest test-repair-links-in-properties-mode ()
  "The repair follows the property-drawer storage mode."
  (test-autoslip-roam--with-repair-vault
    (let ((autoslip-roam-link-storage 'properties))
      ;; No note has the properties yet, so every pair is incomplete.
      (should (= (length (autoslip-roam--find-missing-links)) 4))
      (should (= (autoslip-roam-repair-links nil t) 8))
      (should-not (autoslip-roam--find-missing-links))
      (should (= (test-autoslip-roam--count "^:FZ_PARENT: p$" b-file) 1))
      (should (= (test-autoslip-roam--count "^:FZ_CHILDREN: a,b,c$" parent-file)
                 1)))))

;;; ============================================================================
;;; Commands at work in a real vault
;;; ============================================================================

(defmacro test-autoslip-roam--at-note (id &rest body)
  "Execute BODY at the start of the buffer that visits the note with ID."
  (declare (indent 1))
  `(with-current-buffer
       (find-file-noselect (org-roam-node-file (org-roam-node-from-id ,id)))
     (goto-char (point-min))
     ,@body))

(defmacro test-autoslip-roam--messages (&rest body)
  "Execute BODY and return the messages it shows, joined by newlines."
  (declare (indent 0))
  `(let (messages)
     (cl-letf (((symbol-function 'message)
                (lambda (format &rest args)
                  (when format
                    (push (apply #'format format args) messages))
                  nil)))
       ,@body)
     (string-join (nreverse messages) "\n")))

(defmacro test-autoslip-roam--visited (&rest body)
  "Execute BODY and return the ID of the note it visits, or nil."
  (declare (indent 0))
  `(let (visited)
     (cl-letf (((symbol-function 'org-roam-node-visit)
                (lambda (node &rest _)
                  (setq visited (org-roam-node-id node)))))
       ,@body)
     visited))

(ert-deftest test-command-report-validation-errors ()
  "The command tells a valid address from an invalid one."
  (should (string-match-p
           "PASSED" (test-autoslip-roam--messages
                      (should (autoslip-roam-report-validation-errors "1.2a")))))
  (should (string-match-p
           "FAILED" (test-autoslip-roam--messages
                      (should-not
                       (autoslip-roam-report-validation-errors "1.2.3"))))))

(ert-deftest test-command-diagnose-address ()
  "The command reports the note with the address, or that there is none."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (should (string-match-p
             "FOUND MATCH: '1.2a' extracted from title '1.2a Leaf'"
             (test-autoslip-roam--messages
               (autoslip-roam-diagnose-address "1.2a"))))
    (should (string-match-p
             "No node found with folgezettel '9.9'"
             (test-autoslip-roam--messages
               (autoslip-roam-diagnose-address "9.9"))))))

(ert-deftest test-command-add-backlink-to-parent ()
  "The command links a note and its parent once, in both directions."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (dotimes (_ 2)
      (test-autoslip-roam--at-note "id-1.2a"
        (autoslip-roam-add-backlink-to-parent)))
    (let ((leaf (expand-file-name "1_2a_leaf.org" org-roam-directory))
          (topic (expand-file-name "1_2_topic.org" org-roam-directory)))
      (should (= 1 (test-autoslip-roam--count "\\[\\[id:id-1\\.2\\]" leaf)))
      (should (= 1 (test-autoslip-roam--count
                    "\\[\\[id:id-1\\.2a\\]\\[1\\.2a Leaf\\]\\]" topic))))
    ;; A root has no parent, and nothing is written.
    (should (string-match-p
             "no parent"
             (test-autoslip-roam--messages
               (test-autoslip-roam--at-note "id-1"
                 (autoslip-roam-add-backlink-to-parent)))))
    (should-not (string-match-p
                 "id:id-" (test-autoslip-roam--file-text "1_root.org")))))

(defun test-autoslip-roam--finalize-capture ()
  "Run `org-capture-after-finalize-hook' as a finished capture does."
  (let ((org-note-abort nil))
    (run-hooks 'org-capture-after-finalize-hook)))

(ert-deftest test-new-node-hook-links-the-stored-parent ()
  "The capture hook links the new note to its parent and forgets the parent."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (let ((autoslip-roam--pending-parent-node (org-roam-node-from-id "id-1.2"))
          (autoslip-roam--pending-child-title "1.2a Leaf"))
      (test-autoslip-roam--at-note "id-1.2a"
        (autoslip-roam--process-new-node))
      (test-autoslip-roam--finalize-capture)
      (should-not autoslip-roam--pending-parent-node)
      (should-not autoslip-roam--pending-child-title))
    (should (string-match-p
             (regexp-quote "[[id:id-1.2]")
             (test-autoslip-roam--file-text "1_2a_leaf.org")))
    (should (string-match-p
             (regexp-quote "[[id:id-1.2a][1.2a Leaf]]")
             (test-autoslip-roam--file-text "1_2_topic.org")))))

(ert-deftest test-new-node-hook-links-nothing-when-capture-aborted ()
  "An aborted capture leaves the parent untouched and the hook cleared."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (let ((autoslip-roam--pending-parent-node (org-roam-node-from-id "id-1.2"))
          (autoslip-roam--pending-child-title "1.2a Leaf"))
      (test-autoslip-roam--at-note "id-1.2a"
        (autoslip-roam--process-new-node))
      (let ((org-note-abort t))
        (run-hooks 'org-capture-after-finalize-hook)))
    (should-not (string-match-p
                 (regexp-quote "[[id:id-1.2]")
                 (test-autoslip-roam--file-text "1_2a_leaf.org")))
    (should-not (string-match-p
                 (regexp-quote "[[id:id-1.2a]")
                 (test-autoslip-roam--file-text "1_2_topic.org")))
    ;; The one-time function removed itself.
    (test-autoslip-roam--finalize-capture)
    (should-not (string-match-p
                 (regexp-quote "[[id:id-1.2]")
                 (test-autoslip-roam--file-text "1_2a_leaf.org")))))

(ert-deftest test-capture-puts-parent-link-below-template-body ()
  "A captured child gets its parent link below the template body.
`org-roam-capture-new-node-hook' runs before `org-capture' inserts the
body of the template, so linking then put the Parent Note heading above
the body, for example above a :PREAMBLE: drawer."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (let ((org-roam-capture-templates
           '(("d" "default" plain
              ":PREAMBLE:\n#+AUTHOR: Someone\n:END:\n\n** Overview\n%?\n\n** Parent Note\n\n** Related Notes\n-\n\n** References\n"
              :target (file+head "${slug}.org" "#+title: ${title}\n")
              :unnarrowed t)))
          (autoslip-roam-backlink-heading "Parent Note")
          (autoslip-roam-link-storage 'headings))
      (autoslip-roam-mode 1)
      (unwind-protect
          (autoslip-roam-create-child (org-roam-node-from-id "id-1.2")
                                      "Fresh" "1.2b" t)
        (autoslip-roam-mode -1))
      (let* ((file (car (directory-files org-roam-directory t "fresh")))
             (text (test-autoslip-roam--file-text (file-name-nondirectory file)))
             (link (string-match (regexp-quote "[[id:id-1.2]") text)))
        (should link)
        (should (= 1 (test-autoslip-roam--count "^\\*+ Parent Note" file)))
        (should (< (string-match ":PREAMBLE:" text) link))
        (should (< (string-match "^\\*\\* Parent Note" text) link))
        (should (< link (string-match "^\\*\\* Related Notes" text)))))))

(ert-deftest test-new-node-hook-finds-the-parent-by-address ()
  "Without a stored parent the hook finds the parent by its address."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (let ((autoslip-roam--pending-parent-node nil)
          (autoslip-roam--pending-child-title nil))
      (test-autoslip-roam--at-note "id-3.1"
        (autoslip-roam--process-new-node))
      (test-autoslip-roam--finalize-capture))
    (should (string-match-p
             (regexp-quote "[[id:id-3.1][3.1 Sub]]")
             (test-autoslip-roam--file-text "3_other.org")))))

(ert-deftest test-command-insert-next-child ()
  "The command offers the next address and passes the answers on."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (let (created)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt suggestions &rest _) (car suggestions)))
                ((symbol-function 'read-string) (lambda (&rest _) "Branch"))
                ((symbol-function 'autoslip-roam-create-child)
                 (lambda (node title &optional address &rest _)
                   (setq created (list (org-roam-node-id node) title address)))))
        (test-autoslip-roam--at-note "id-1.2"
          (autoslip-roam-insert-next-child)))
      (should (equal created '("id-1.2" "Branch" "1.2b"))))))

(ert-deftest test-command-insert-next-child-refuses-wrong-address ()
  "An address that is in use or not a child creates no note."
  (dolist (choice '("1.2a" "3.4"))
    (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) choice))
                ((symbol-function 'y-or-n-p) #'ignore)
                ((symbol-function 'autoslip-roam-create-child)
                 (lambda (&rest _) (ert-fail "A note was created"))))
        (test-autoslip-roam--at-note "id-1.2"
          (autoslip-roam-insert-next-child))))))

(ert-deftest test-create-child-returns-the-captured-node ()
  "A finished capture gives the new node, even when the database is behind."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (cl-letf (((symbol-function 'org-roam-capture-)
               (lambda (&rest args)
                 (let ((node (plist-get args :node)))
                   (test-autoslip-roam--create-temp-org-file
                    "new.org"
                    (format ":PROPERTIES:\n:ID: %s\n:END:\n#+title: %s\n"
                            (or (org-roam-node-id node) "id-new")
                            (org-roam-node-title node)))))))
      (let ((node (autoslip-roam-create-child
                   (org-roam-node-from-id "id-1.2") "Branch" nil t)))
        (should (equal "1.2b Branch" (org-roam-node-title node)))))))

(ert-deftest test-insert-link-advice-adds-reciprocal-link ()
  "Inserting a link to a note adds one link back, unless that is turned off."
  (dolist (autoslip-roam-auto-crosslink '(t nil))
    (test-autoslip-roam--with-vault '("1. Root" "3 Other")
      (test-autoslip-roam--at-note "id-1"
        (goto-char (point-max))
        (autoslip-roam--org-insert-link-advice
         (lambda (&rest _)
           (insert "[[id:id-3][3 Other]]")
           (backward-char 3)))
        (save-buffer))
      (should (= (if autoslip-roam-auto-crosslink 1 0)
                 (test-autoslip-roam--count
                  "\\[\\[id:id-1\\]"
                  (expand-file-name "3_other.org" org-roam-directory)))))))

(ert-deftest test-tree-visit-opens-the-note-on-the-line ()
  "RET in the tree visits the note of the line and explains an empty line."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (save-window-excursion
      (autoslip-roam-show-tree)
      (unwind-protect
          (progn
            (goto-char (point-min))
            (should (string-match-p
                     "No node on this line"
                     (test-autoslip-roam--messages
                       (should-not (test-autoslip-roam--visited
                                     (autoslip-roam-tree-visit))))))
            (search-forward "1.2a Leaf")
            (should (equal "id-1.2a" (test-autoslip-roam--visited
                                       (autoslip-roam-tree-visit)))))
        (kill-buffer autoslip-roam-tree-buffer-name)))))

(ert-deftest test-chain-buffer-visit-and-insert ()
  "The chain buffer visits its notes and inserts the chain into the source."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (save-window-excursion
      (test-autoslip-roam--at-note "id-1.2a3"
        (goto-char (point-max))
        (autoslip-roam-show-chain-of-thought))
      (with-current-buffer autoslip-roam-chain-buffer-name
        (unwind-protect
            (progn
              (goto-char (point-min))
              (search-forward "1.2 Topic")
              (should (equal "id-1.2" (test-autoslip-roam--visited
                                        (autoslip-roam-chain-visit))))
              (autoslip-roam-chain-insert-into-source))
          (kill-buffer autoslip-roam-chain-buffer-name))))
    (let ((text (test-autoslip-roam--file-text "1_2a3_twig.org")))
      (dolist (id '("id-1]" "id-1.2]" "id-1.2a]"))
        (should (string-match-p (regexp-quote (concat "[[id:" id)) text))))))

(ert-deftest test-crosslinked-chains-insert-into-source ()
  "The chains of the notes under Cross References go to the source note."
  (test-autoslip-roam--with-vault test-autoslip-roam--vault-titles
    (test-autoslip-roam--at-note "id-3.1"
      (goto-char (point-max))
      (insert "** " autoslip-roam-crosslink-heading
              "\n[[id:id-1.2a][1.2a Leaf]]\n")
      (save-buffer)
      (goto-char (point-min))
      (save-window-excursion
        (autoslip-roam-show-crosslinked-chains)
        (unwind-protect
            (autoslip-roam-chain-insert-into-source)
          (kill-buffer))))
    (let ((text (test-autoslip-roam--file-text "3_1_sub.org")))
      (should (string-match-p
               (regexp-quote autoslip-roam-chain-crosslink-heading) text))
      (should (string-match-p (regexp-quote "[[id:id-1.2]") text)))))

(ert-deftest test-children-property-is-removed-when-empty ()
  "An empty list of children removes the property and leaves the others."
  (with-temp-buffer
    (org-mode)
    (insert ":PROPERTIES:\n:ID: x\n:END:\n#+title: 1. Root\n")
    (autoslip-roam--set-children-property-ids '("a" "b" "a"))
    (should (string-match-p "^:FZ_CHILDREN: +a,b$" (buffer-string)))
    (autoslip-roam--set-children-property-ids nil)
    (should (equal (buffer-string)
                   ":PROPERTIES:\n:ID: x\n:END:\n#+title: 1. Root\n"))))

(provide 'test-autoslip-roam)

;;; test-autoslip-roam.el ends here

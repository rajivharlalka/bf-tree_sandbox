# Sandbox for Bf-tree

This repository is my sandbox implementation of parts of the paper [Bf-tree](https://vldb.org/pvldb/vol17/p3442-hao.pdf) in zig.

A lot of AI and agents were used in generation as my aim was to look at results and have a demo implementation.

### Parts implemented

1. Circular Ring Buffer

- mimics pages using a Node struct which can have a max 48 integers(4Kb record size in total).
- head, tail and second-chance addr for the copy-on-access region and in-place update region.

Find my review on the paper here: https://rajivharlalka.in/posts/bf-tree

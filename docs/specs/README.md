# Specs

Write a spec before building a feature that touches several screens, changes stored data, or changes how signing or installing works. Small changes only need an issue.

Name the file after the feature, such as `first-run.md`, and link it from its issue and from [FEATURES.md](../FEATURES.md). Update the spec if the plan changes while building.

## Template

```markdown
# Feature name

Issue: #N
Status: draft | agreed | built

## Goal
Who this is for and what they can do afterwards that they can't do now.

## Behaviour
What the person sees and does, step by step.

## Edge cases
No network, no certificate, empty lists, cancelling, iOS 15.

## Not included
What this deliberately leaves out.

## Done when
A checklist that someone else could test.
```

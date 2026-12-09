# Branch Management

## 1. Purpose and Applicability

This document establishes the standard branch management and source integration policy for repositories adopting the CadenaBitcoin development branch model.

The policy complements `GOVERNANCE.md`, `CONTRIBUTING.md`, `AI_AUTHORIZATION.md` and `DEVELOPMENT_METHODOLOGY.adoc`.

It defines source integration procedures but does not independently grant implementation, merge, release or deployment authority.

The terms MUST and MUST NOT are used as defined in `AI_AUTHORIZATION.md` Section 1: they express mandatory requirements and prohibitions.

## 2. Authoritative Branches

The standard repository lifecycle consists of three long-lived branches:

| Branch | Responsibility |
|---|---|
| `development` | Default branch, active development integration and ordinary implementation acceptance |
| `staging` | Pre-production source promotion and verification |
| `production` | Authoritative production source baseline |

The standard source promotion sequence is:

`development → staging → production`

The GitHub default branch MUST be `development`. No other long-lived branch is part of the lifecycle, and Section 6 forbids `main`.

## 3. Working Branches

Ordinary implementation work originates from the current authoritative integration branch.

Issue-related working branches should follow the naming convention:

`issue/<number>-<short-description>`

Where changes may originate and how they reach the remote repository is governed by `AI_AUTHORIZATION.md` Section 5.

The applicable repository governance determines whether locally prepared commits may be integrated directly or require a pull request.

## 4. Source Promotion

Normal development takes place through `development`.

The `staging` and `production` branches represent controlled source promotion stages rather than independent development environments.

Environment-specific configuration must not lead to unnecessary divergence of application logic.

Source integration, source promotion, deployment authorization and actual deployment remain separate concepts.

Any automated consequences of a branch update must be documented and understood before the operation is authorized.

## 5. Exceptional Changes

Repository-specific governance may establish controlled exceptions to the normal promotion sequence, including urgent hotfix procedures.

Such exceptions must define:

- Applicable circumstances.
- Required authorization.
- Permitted integration target.
- Verification requirements.
- Reconciliation into other authoritative branches.

An exception MUST NOT bypass `AI_AUTHORIZATION.md`.

## 6. The `main` Branch and Legacy Branches

A repository adopting this policy MUST NOT have a branch named `main`, and `main` MUST NOT be the GitHub default branch. A new repository MUST NOT create one.

A repository that still has a `main` branch MUST retire it. Until it is retired, `main` MUST NOT be used as an integration, promotion or release target.

Before `main` is retired, the responsible human MUST verify that:

- every commit on `main` that has value is on `development` or preserved by an explicit reference;
- every open pull request targeting `main` has been retargeted to `development` or closed;
- no automation, documentation or external reference still depends on `main`;
- `development` is the GitHub default branch.

Retiring `main` deletes a long-lived branch. It MUST be explicitly authorized by the responsible human, and an assistant MUST NOT do it on its own initiative.

Historical branches other than `main` may be retained where they serve an explicit technical or archival purpose. None of them may be deleted solely because its name does not conform to the current standard.

## 7. Repository-Specific Adaptations

Repository-specific integration restrictions, branch protection settings, review requirements, promotion triggers and release procedures must be documented explicitly.

The absence of technically enforced branch protection does not constitute authorization to disregard the adopted governance policy.

Documentation must distinguish between intended governance and independently enforced restrictions.
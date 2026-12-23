# Optional Challenge 6 - Secure on Azure

[Previous Challenge](challenge-05.md) - **[Home](../Readme.md)** - [Next Challenge](challenge-07.md)

## Goal

Verify Defender for Servers protection on the migrated VMs and connect a discovery or assessment finding from Azure Catalyst to a post-migration security check.

## Prerequisites

* Learners have **Owner on the Hack subscription**. Subscription-wide plan changes affect every learner, so do not change shared settings without instructor approval.
* For plan-dependent checks, the instructor confirms that the subscription's Defender CSPM and Defender for Servers plans are enabled and their costs are approved. If a plan is unavailable, skip checks that require it and still review the migrated VM's security settings.

> [!NOTE]
> In the hosted environment, Defender plans are likely already enabled on the shared subscription through Azure Policy enforcement. Verify the current status of both required plans before requesting activation; do not disable or downgrade policy-managed plans.

## Actions

* Check the existing Defender plans first. Only the instructor enables missing plans after approval. Where available, inspect endpoint protection and review alerts and recommendations for your lab resources.
* Compare one Catalyst security finding, if available, with Defender for Cloud recommendations on the equivalent migrated VM. If Catalyst Insights has not populated, use a readiness or boot-security finding from Challenge 4 and label any missing evidence.
* Record the migrated VM's actual security type. If it uses Trusted Launch, verify the Secure Boot and vTPM settings without changing them.

## Success criteria

* You recorded one security follow-up and either verified the protection status of your migrated servers or documented which checks were unavailable.

## Learning resources
* [Deploy Defender for Servers](https://learn.microsoft.com/en-us/azure/defender-for-cloud/tutorial-enable-servers-plan)
* [Azure Catalyst security insights](https://learn.microsoft.com/en-us/azure/migrate/insights-overview?view=migrate)

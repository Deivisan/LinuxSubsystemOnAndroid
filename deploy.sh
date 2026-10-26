#!/system/bin/sh
#
# This is the public LSA source checkout, not an installable LSADeploy
# directory. The deployer used by releases lives in deploy/deploy.sh and is
# copied to the root of a generated LSADeploy package by the release builder.
#
set -eu

printf '%s\n' 'This checkout contains LSA source, not a ready-to-install LSADeploy package.' >&2
printf '%s\n' 'Build a release with tools/build_deploy_package.ps1, then extract the generated LSADeploy directory on the phone.' >&2
printf '%s\n' 'See docs/DEPLOYMENT.md for the supported build and installation flow.' >&2
exit 2

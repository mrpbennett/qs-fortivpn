# FortiVPN Glossary

## Privileged Controller

The root-owned program that owns FortiVPN configuration, lifecycle operations,
and non-secret readiness reporting.

## Controller Interface Version

The compatibility contract between the plugin or installed CLI and the
Privileged Controller. It is independent of release versions.

## Configuration State

A non-secret readiness classification for FortiVPN configuration: missing,
incomplete, ready, or invalid.

## Password Source

Whether the controller obtains the VPN password from the copy saved in the
root-owned gateway config (`stored`) or fetches it from 1Password at connect
time (`1password`). The status action reports the active source as
`passwordSource`.

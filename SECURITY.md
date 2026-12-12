# Security policy

## Report a vulnerability privately

Do not open a public issue for a security problem. Use GitHub's private
reporting instead:

1. Open the repository on GitHub:
   <https://github.com/joshuanewton/satellites>.
2. Go to the **Security** tab and choose **Report a vulnerability**.
3. Say what is wrong, which script and version, and how to reproduce it with a
   fake `HOME` and stubs (see `tests/run.sh`). Leave out personal data: no
   home paths, simulator UDIDs, host names or logs that hold them.

You get an answer in the advisory. A fix is released as a new version, with a
line in [CHANGELOG.md](CHANGELOG.md) once it is public.

The same form takes reports of a conduct problem
([CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)): start the title with "Conduct".

## What counts as a security problem

Satellites runs with your user's rights. These count:

- a script that deletes, stops or changes something outside its documented
  scope (a protected simulator, a folder that is not build output, a process
  that no Satellites wrapper started);
- a dry run or observe mode that changes something;
- a setting or file that lets another local user or a repository's content run
  commands through Satellites;
- a network call, or personal data in a log that the docs say holds none.

simslim is a separate project: report its problems to
<https://github.com/MobAI-App/simslim>.

## Supported versions

| Version | Supported |
|---|---|
| 0.1.x | yes |

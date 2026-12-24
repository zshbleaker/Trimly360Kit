# Security

## What the library handles

Video files that may come from anywhere. A damaged or hostile file must not crash
the process, make it read far more than the format needs, or make it use an
unbounded amount of memory. A report of a file that does any of that is welcome.

The library reads only through the URL or the byte source the caller gives it,
and makes no network connections of its own.

## Supported versions

Nothing is released yet. From the first release on, fixes go into the newest
version of the newest major version.

## Reporting a vulnerability

Please report it privately, through GitHub: open the repository's **Security**
tab and choose **Report a vulnerability**. Do not open a public issue or pull
request for it.

Include the version or commit, the platform and system version, and steps to
reproduce, preferably with a small file made up for the purpose. Do not attach
footage from a real camera: it carries serial numbers, times and often GPS
positions.

The report is answered in the private advisory, where a fix is prepared and, when
it is released, published with credit to the reporter unless they prefer not to be
named. This is a small project and promises no response time.

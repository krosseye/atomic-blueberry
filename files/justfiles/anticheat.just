# Check this boot against the Easy Anti-Cheat Linux v2 requirements
[group('gaming')]
check-anticheat:
    -/usr/bin/pkexec /usr/bin/bash /usr/libexec/atomic-blueberry/check-anticheat.sh

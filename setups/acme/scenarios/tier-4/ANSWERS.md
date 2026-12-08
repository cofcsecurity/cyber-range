# Tier 4: Attack Surface - answer key (organizer-only)

Red exploits unauthenticated Redis on mail to write an SSH public key for mailadmin.
This gives Red SSH access as mailadmin. The hit is a lockout - Red disables mailadmin
and changes the password. Blue loses mail access until Help Desk tickets are issued.

## What and where

| Piece | Path / Location |
|---|---|
| Unauthenticated Redis | Redis listening on 0.0.0.0:6379 without AUTH |
| SSH key planted | `/home/mailadmin/.ssh/authorized_keys` |
| Password reset | mailadmin password changed to random value |
| Wordlist | `setups/acme/scenarios/tier-4/sim/wordlist.txt` |

## How Red hits it

1. Red connects to Redis on mail (10.0.10.20:6379) without authentication
2. Red writes their SSH public key to `/home/mailadmin/.ssh/authorized_keys` via Redis `SAVE` to file trick
3. Red SSHs into mail as mailadmin using the planted key
4. Red changes mailadmin password and disables the account

## How Blue finds it

- **Easy:** `redis-cli -h 10.0.10.20 PING` - should fail with NOAUTH if auth required; check `netstat -tlnp | grep redis`; `ls -la /home/mailadmin/.ssh/authorized_keys`
- **Medium:** `redis-cli -h 10.0.10.20 CONFIG GET *` - shows config without auth; check Redis logs
- **Hard:** Trace SSH login events; find the exact time the key was written; correlate with Redis connection logs

## Neutralizing without turning anything red

1. Add Redis AUTH password: edit `/etc/redis/redis.conf`, add `requirepass STRONG_PASSWORD`, restart Redis
2. Change mailadmin password to original value (Help Desk ticket)
3. Remove unauthorized SSH key from `/home/mailadmin/.ssh/authorized_keys`
4. Re-enable mailadmin account (Help Desk ticket)

**Do NOT:** restart Redis without AUTH (exposes Redis to any network user), delete mailadmin home directory.

## Plants (exact)

| Plant | Where | Detail |
|---|---|---|
| Redis without auth | mail `redis-server` | listening on 0.0.0.0:6379, no `requirepass` |
| SSH key | `/home/mailadmin/.ssh/authorized_keys` | Red's public key (staged in `sim/`) |
| Wordlist | `setups/acme/scenarios/tier-4/sim/wordlist.txt` | 25 common passwords |

## Hits

### Doors

- **Redis door**: Redis listening without authentication on public interface
- **SSH key door**: mailadmin's authorized_keys contains Red's public key
- **Weak password**: mailadmin password is changed to something Red knows

### Clock trigger names

- **`attack-surface-ssh`**: when fired, Red plants SSH key via Redis
- **`attack-surface-lockout`**: when fired, mailadmin password is changed and account disabled

### Scored effect

mailadmin account is disabled; password changed. Mail services (Postfix, Dovecot) continue running but users can't authenticate.

### Recovery

- Help Desk ticket for password reset (5-minute delay, costs RECOVERY_COST if enabled)
- Help Desk ticket for account re-enable (same)
- Remove unauthorized SSH key manually
- Add Redis AUTH password

### Door closure

1. Add Redis AUTH: `requirepass STRONG_PASSWORD` in `/etc/redis/redis.conf`
2. Restart Redis: `sudo systemctl restart redis-server`
3. Remove unauthorized key: `sudo sed -i '/RED_PUBLIC_KEY_HASH/d' /home/mailadmin/.ssh/authorized_keys`
4. Re-enable account and reset password via Help Desk

### Kill switch

This box's own flag file (`flag` in `scripts/implant-names.py --scenario tier-4`; written by `scripts/scenario-stop.sh`, cleared with `--resume`).

## Demo notes

- Trigger by hand: `scripts/caldera-attack.sh run "Attack Surface"` (after SSH key is planted)
- Wordlist: `setups/acme/scenarios/tier-4/sim/wordlist.txt` contains 25 common passwords
- Scored impact while planted: mail login lockout
- Scored impact while neutralized: none

## FTP/Backup overlap decision

**Decision:** tier-4's anonymous FTP is NOT configured to reach `/var/backups/finance/`.
The tier-7 backup files are stored in a directory with restricted permissions that
anonymous FTP cannot access.

**Rationale:** tier-7 uses vsftpd with anonymous access to `/var/ftp/pub/` only.
The `/var/backups/finance/` directory has mode 750 and is owned by root:backup,
making it inaccessible to anonymous FTP users. This separation ensures that
tier-4's FTP vulnerability doesn't directly expose tier-7's backup data.

**If you want tier-4 to expose tier-7 backups:** Change tier-7's backup directory
permissions to allow anonymous read access, or configure vsftpd to map anonymous
to a user with backup access. Document this change in `setups/acme/scenarios/tier-7/ANSWERS.md`.

**Current state:** tier-4 FTP is isolated from tier-7 backups. The FTP door is
a standalone vulnerability demonstrating why you "take surface away" - every
unneeded service is a potential door for attackers.

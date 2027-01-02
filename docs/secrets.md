# Secrets

This repo uses [sops-nix](https://github.com/Mic92/sops-nix) with age keys. The
encrypted files are committed; each host decrypts the ones it has a key for at
activation and puts the plaintext under `/run/secrets` (a tmpfs) or at the
`path` a secret asks for.

## The files and who can read them

| File | Recipients (`.sops.yaml`) | Declared by |
|------|---------------------------|-------------|
| `secrets/common.yaml` | both workstations, homelab key | `modules/nixos/core/sops.nix` (Tailscale, ExpressVPN), `modules/nixos/core/zach-nas.nix` |
| `secrets/workstation.yaml` | both workstations | `modules/nixos/workstation/secrets.nix` (GitHub and tailnet SSH keys); `exa_api_key` is read with `sops -d` by `modules/home/claude-mcp.nix` |
| `secrets/homelab.yaml` | both workstations, homelab key | the service modules in `modules/nixos/homelab/services/`; `hosts/homelab/beta` (`beta_array_key`); `modules/nixos/homelab/alerts.nix` (`ntfy_topic`); `backup.nix` and `nas/backup-server.nix` there (`restic_*`); `reimage` (`<name>_ssh_host_ed25519_key`) |

So workstations can decrypt (and edit) everything. Homelab nodes hold the
homelab key and can decrypt only `common.yaml` and `homelab.yaml`: alpha has no
GitHub keys and no tailnet SSH key (so it can't SSH into the laptops), and
`sops -d secrets/workstation.yaml` fails there by design.

A host only gets the secrets that the modules it imports declare. Workstations
don't import the homelab services, so they never write the Authentik or RomM
secrets to `/run/secrets`, even though their key could decrypt them.

Homelab nodes can read each other's secrets in `homelab.yaml`. In particular,
alpha could decrypt `beta_array_key`, which unlocks [beta's data
drives](beta.md#storage), though
only someone with the drives could use it. Never change or delete that key
while drives depend on it; without it they only open with their recovery
passphrases.

## Keys

- **Workstations**: each has its own key at `~/.config/sops/age/keys.txt`
  (`age.keyFile` in `core/sops.nix`, and `SOPS_AGE_KEY_FILE` for the `sops`
  CLI).
- **Homelab**: one key shared by homelab nodes. It was generated on a
  workstation and lives there at `~/.config/sops/age/homelab.txt`. `reimage`
  copies it to `/var/lib/sops-nix/key.txt` on the node (root-only), which is
  where `modules/nixos/homelab/default.nix` points `sops.age.keyFile`. Editing
  secrets happens on workstations, not on the node.

All three private keys are backed up in 1Password. There is no separate
offline admin key: if a workstation dies, restore its key from 1Password (or
use the other workstation). If 1Password and both workstations were lost, the
secrets would be unrecoverable and would have to be recreated.

## Editing

From the repo root on a workstation (the dev shell isn't needed; `sops` is
installed system-wide):

```bash
sops secrets/homelab.yaml       # opens decrypted in $EDITOR, re-encrypts on save
```

## Adding a secret

1. Add the value to the file whose recipients should see it:
   `sops secrets/<common|workstation|homelab>.yaml`.
2. Declare it in the module that uses it. `common.yaml` is the default
   (`sops.defaultSopsFile`); anything else needs `sopsFile`:

   ```nix
   sops.secrets."my_service_token" = {
     sopsFile = ../../../../secrets/homelab.yaml;   # relative to the module
     mode = "0400";
     # owner, group, path as needed; default path is /run/secrets/<name>
   };
   ```

   Use `config.sops.secrets."my_service_token".path` to refer to it, never a
   hardcoded `/run/secrets/...`.

3. If the same secret is used by two roles (like `expressvpn_credentials`,
   used by `workstation/vpn` and `homelab/services/arr.nix`), it belongs in
   `common.yaml`. Identical declarations in two modules merge.

### Secrets inside env files: `sops.templates`

Containers usually want an env file mixing secrets with plain settings. Don't
write a secret into a Nix string (it would end up in the world-readable store).
Use a template with placeholders; sops-nix renders it at activation next to
the secrets:

```nix
sops.templates."romm.env".content = ''
  DB_PASSWD=${config.sops.placeholder."romm_db_password"}
'';
# ...
environmentFiles = [ config.sops.templates."romm.env".path ];
```

`immich.nix`, `romm.nix` and `authentik.nix` work this way. Note that
`authentik.nix`'s template uses `portainer_oauth_client_secret`, which is
declared in `portainer.nix`, so those two modules have to be imported
together.

## Adding a recipient

For a new workstation:

1. On the new machine:

   ```bash
   mkdir -p ~/.config/sops/age
   nix shell nixpkgs#age -c age-keygen -o ~/.config/sops/age/keys.txt
   chmod 600 ~/.config/sops/age/keys.txt
   ```

   Save the private key in 1Password and note the public key (`age1...`).
2. On a workstation that can already decrypt: add the public key under `keys:`
   in `.sops.yaml` and to the `creation_rules` of every file the new host
   should read.
3. Re-encrypt each affected file for the new recipient list:

   ```bash
   sops updatekeys secrets/common.yaml
   sops updatekeys secrets/workstation.yaml
   sops updatekeys secrets/homelab.yaml
   ```

4. Commit, pull on the new host, rebuild.

A new homelab node needs none of this: it uses the existing homelab key.

To remove a recipient, delete it from `.sops.yaml`, run `sops updatekeys` on
each file, and rotate the secrets it could read (an old key can still decrypt
old revisions from git history).

## After a reimage

- **Workstation**: restore `~/.config/sops/age/keys.txt` from 1Password,
  `chmod 600` it, clone the repo and rebuild.
- **Homelab node**: nothing to do; `reimage` puts the homelab key and the
  node's SSH host key back.

## Not in sops

`modules/nixos/workstation/vpn/expressvpn.ovpn` is committed in plain text and
contains a certificate and an RSA private key. That's ExpressVPN's generic
client certificate (`CN=expressvpn_customer`), shipped identically to every
customer in their manual-setup files, not a personal credential. The personal
login (`expressvpn_credentials`) is in `secrets/common.yaml`.

## Troubleshooting

- **"Failed to get the data key"**: the host's key isn't a recipient of that
  file. Check `.sops.yaml`, then `sops updatekeys` the file from a workstation.
  On a homelab node this is expected for `workstation.yaml`: if a module there
  declares a secret from it, move the secret or the declaration.
- **Wrong owner or mode on a secret**: set `owner`, `group` and `mode` in the
  declaration.
- **Key file not found**: workstations need `~/.config/sops/age/keys.txt`;
  homelab nodes need `/var/lib/sops-nix/key.txt` (rerun `reimage` or copy the
  key there as root with mode 600).

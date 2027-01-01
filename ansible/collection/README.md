# realsystem.adsb

One role, [`node`](roles/node/README.md): an ADS-B receiver on a machine of its own or beside other software.

```yaml
# requirements.yml
collections:
  - name: git+https://github.com/realsystem/adsb.git#/ansible/collection/
    type: git
    version: <commit>
```

Ansible 2.17 or newer. Targets: Ubuntu 26.04, Debian 13.

# Odoo Installer
<img alt="image" src="https://github.com/user-attachments/assets/077ae61a-7870-41d0-a792-a628596e1e51" />

![OS](https://img.shields.io/badge/OS-Ubuntu%2022.04%20%7C%2024.04%20%7C%2026.04%20%7C%20Debian%2012%20%7C%2013-blue)
![Odoo](https://img.shields.io/badge/Odoo-8.0%20to%2020.0-purple)
![License](https://img.shields.io/badge/License-MIT-green)

Scripts for installing, updating, and optimizing Odoo Community Edition.

---

## About Odoo and the Ecosystem

**Odoo** is one of the world's most popular open-source ERP/CRM software suites, built on a modular architecture in Python and PostgreSQL. It allows you to manage any business process (accounting, sales, inventory, manufacturing, e-commerce) through integrated modules.

### Reference Associations
* **[OCA (Odoo Community Association)](https://odoo-community.org/):** An international non-profit organization that promotes collaborative development of Odoo features and supports the growth of the global community by maintaining thousands of tested, vendor-independent module repositories.
* **[Odoo Italia (odoo-italia.org)](https://www.odoo-italia.org/):** The reference association for the Italian market. It plays a key role in bringing together the national community, promoting Italian tax regulations (such as electronic invoicing and VAT registers), coordinating localization, and sharing best practices for adopting Odoo in Italian companies.


---

## `setup.sh`

Manages the entire installation lifecycle, module synchronization, and system updates.

### Functions and Execution Logic
* **Existing Installation Check (Port 8069):**
  * Detects whether Odoo is already running. If so, prompts whether to start the full update procedure.
  * Forces `UTF-8` encoding (`en_US.UTF-8`), manages the time zone (`tzdata`), and sets the keyboard layout.
  * Queries the GitHub APIs to automatically generate or read the `oca.txt` file, excluding unit test repositories, `openupgrade`, `.github`, and `OCB`.
* **Module and Dependency Synchronization:**
  * Selects the Odoo version (from `8.0` to `20.0`).
  * Runs `clone` or `pull` on OCA repositories filtered by branch, automatically creates module symlinks in `custom_addons`, and aligns Python dependencies by reading `requirements.txt` files.
* **Services:**
  * Configures initial auto-tuning for PostgreSQL and Odoo, generates the automated backup script (`odoo_backup.sh`), log rotation (`logrotate`), and the `systemd` daemon.
* **Health Check & Final Testing:**
  * Verifies the operational status of the HTTP port (`8069`), runs checks against web endpoints (`/web/health`, `/web/database/selector`), and validates the JSON-RPC endpoint.

---

## `tools/odoo_optimizer.sh`

Benchmarking script for PostgreSQL and Odoo.

### Functions and Execution Logic
* **Dynamic Hardware Auto-Tuning:**
  * Maps RAM and CPU cores (`nproc`) to calculate and inject optimal parameters into `postgresql.conf` (`shared_buffers`, `effective_cache_size`, `work_mem`, `maintenance_work_mem`, `max_connections`) and `odoo.conf` (`workers`).
* **CLI Control Options:**
  * `--test`: Runs a dry-run simulation generating a report with tuning recommendations without modifying any files or restarting services.
  * `--debug`: Enables verbose, real-time atomic tracing (`set -x`).
  * `--help` / `-h`: Displays the built-in usage guide.
* **Built-in Benchmark:**
  * Runs transactional database tests via `pgbench` (measuring Transactions Per Second - TPS).
  * Runs HTTP stress tests on port `8069` via `ab` (Apache Bench) to verify worker responsiveness.
## Quick Start

Run the installer directly with a single command as `root` (or via `sudo`):

```bash
bash <(curl -fsSL [https://raw.githubusercontent.com/mrpink77it/odoo-scripts/main/start.sh](https://raw.githubusercontent.com/mrpink77it/odoo-scripts/main/start.sh))
 

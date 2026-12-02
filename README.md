# Innlight

A sleek map of inns where a mage can be reached with the **Scroll of Liminal Passage** on WoW Forever.

Innlight is built on **LibSharedScrollsNetwork-3.0**, so it shares hosts with every addon using that library for seamless cross-addon communication.

## Status

v0.1 prototype

## Slash Commands

- `/inn` — Toggle the inn map
- `/inn api` — Show API reference
- `/inn demo` — Run demo mode
- `/inn status` — Show connection status
- `/inn list on|off` — Toggle inn listing

## Deployment

Deploy to your WoW Forever install:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/deploy.ps1
```

Or on macOS/Linux:

```bash
./scripts/deploy.sh
```

## Credits

- **LibSharedScrollsNetwork-3.0** by exeDavid (MIT)

## License

MIT — See LICENSE for details.

# Supermarket Simulation

Source code for the Second Life supermarket simulation.

## Repository scope

- `Backend/` — FastAPI and MySQL backend used by the in-world objects.
- `LSL/` — Linden Scripting Language scripts for the trolley, cashier, shelves,
  product displays, and temporary product visuals.

The backend expects runtime secrets in a local `.env` file. Use
`Backend/.env.example` as the configuration template; real secrets are excluded
from version control.

The LSL scripts keep `API_BASE_URL` and `API_KEY` blank in the public source.
Configure those values only in the runtime objects before using the simulation.

---
description: Build and run the Ktor gRPC server locally.
allowed-tools: Bash(*)
user-invocable: true
---

# Run Server

Run the gRPC server locally.

## Steps

1. Start the server:
   ```bash
   ./gradlew :server:app:run
   ```

2. The server will start listening on port 50051 (default gRPC port).

3. Test the server is running:
   ```bash
   grpcurl -plaintext localhost:50051 list
   ```

## Notes

- The server uses PostgreSQL for persistence (configure connection in server/app/src/main/resources/application.conf)
- There is no deployed server: the AWS stack was torn down on 2026-12-12 (see `server/TEARDOWN.md`)
- The server implements the gRPC service definitions from the Wire/proto files

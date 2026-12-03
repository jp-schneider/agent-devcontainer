## Nested Container Engine
Only applies when `DOCKER_HOST` is `tcp://nested-engine:2375` (`DEVCONTAINER_NESTED_ENGINE=1`).

`docker`, `docker compose` and `docker buildx` talk to a separate Docker engine in the service
`nested-engine`, not to the user's host. Use it freely to build, run and debug containers and
compose stacks.

- **Ports:** published ports are at `nested-engine:<port>`, not `localhost`
  (`curl http://nested-engine:8080`).
- **No workspace bind mounts:** the engine doesn't see `/app`. `-v /app/...` or `./src:/src` in a
  compose file mounts an empty directory. Get files in through the build (`COPY`; the build context
  is sent from here) or named volumes. Don't work around it (copying the workspace into a volume
  wholesale, `docker cp` of secrets); if a stack really needs a bind mount, tell the user.
- **Don't** try to reach the host's Docker or mount host paths: there are none to reach.
- **Clean up** what you start: `docker compose down -v`, `docker rm -f`, and `docker system prune`
  when disk gets tight. Everything persists across container rebuilds.
- **Limits:** memory and process count are capped for everything in the engine; an OOM kill of a
  nested container is likely that limit, so tell the user rather than retrying.

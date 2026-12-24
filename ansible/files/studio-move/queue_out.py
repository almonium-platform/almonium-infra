# Take every waiting message of the named queues without acknowledging it, write them to a
# file, and close: the broker puts them back, so the source keeps its copy.
import os, pickle
import kombu
from django.conf import settings
queues = os.environ["MOVE_QUEUES"].split(",")
conn = kombu.Connection(settings.CELERY_BROKER_URL); conn.connect()
ch = conn.channel()
out, counts = [], {}
for q in queues:
    while True:
        m = ch.basic_get(q, no_ack=False)
        if m is None:
            break
        info = m.delivery_info
        out.append((q, info.get("exchange", ""), info.get("routing_key", q), m.body, dict(m.properties)))
        counts[q] = counts.get(q, 0) + 1
with open("/tmp/queue.dump", "wb") as f:
    pickle.dump(out, f)
conn.close()
print("OUT>>", counts, "total", len(out), "bytes", os.path.getsize("/tmp/queue.dump"))

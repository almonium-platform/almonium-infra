# Publish the carried messages where they were published before: same exchange, routing key,
# body and properties. The queues exist already (this host's workers declared them).
import pickle
import amqp, kombu
from django.conf import settings
msgs = pickle.load(open("/tmp/queue.dump", "rb"))
conn = kombu.Connection(settings.CELERY_BROKER_URL); conn.connect()
ch = conn.channel()
ch.confirm_select()
counts = {}
for q, exchange, rk, body, props in msgs:
    ch.basic_publish_confirm(amqp.Message(body, **props), exchange=exchange, routing_key=rk, mandatory=True)
    counts[q] = counts.get(q, 0) + 1
conn.close()
print("IN>>", counts, "total", len(msgs))

from handlers import deps


def handler(event, context):
    return deps.broadcaster().handle_records(event.get("Records", []))

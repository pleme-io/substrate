import yaml


def say(word):
    return yaml.safe_dump({"says": word})


print(say("tick"), end="")

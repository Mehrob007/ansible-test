.PHONY: up down status ping lint check diff

up:
	./lab.sh up

down:
	./lab.sh down

status:
	./lab.sh status

ping:
	ansible all -m ping

lint:
	./lab.sh lint

check:
	ansible-playbook playbook.yml --check --diff

apply:
	ansible-playbook playbook.yml


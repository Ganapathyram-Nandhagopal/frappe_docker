# MariaDB for Frappe v15. Frappe v15 is tested against MariaDB 10.6-10.8
# (it warns above 10.8), so we pin the 10.6 LTS line.
FROM mariadb:10.6

COPY frappe.cnf /etc/mysql/conf.d/frappe.cnf

# The Render disk is mounted at /var/lib/mysql-data. The data directory is a
# subfolder so the disk's lost+found folder is not mistaken for a database.
CMD ["mariadbd", "--datadir=/var/lib/mysql-data/db"]
EXPOSE 3306

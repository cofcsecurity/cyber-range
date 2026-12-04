from scoring_engine.engine.basic_check import BasicCheck


class RangeMailRoundTrip(BasicCheck):
    required_properties = ["mailbox"]
    # {0}=host (bare) {1}=mailbox; password via the SE_SECRET_0 env var.
    # SMTP uses port 25 and IMAP port 143 - the standard mail ports this
    # service is seeded with (a single host:port cannot serve both). The
    # python -c body contains NO literal curly braces, so str.format only
    # substitutes {0} and {1}.
    CMD = (
        "python3 -c "
        "\"import smtplib,imaplib,uuid,os;"
        " host='{0}'; box='{1}'; pw=os.environ['SE_SECRET_0'];"
        " tok='CT-' + uuid.uuid4().hex;"
        " s=smtplib.SMTP(host, 25); s.sendmail(box, box, 'Subject: ' + tok + chr(10) + 'body'); s.quit();"
        " m=imaplib.IMAP4(host, 143); m.login(box, pw); m.select('INBOX');"
        " r=m.search(None, 'SUBJECT', tok); n=r[0].split()[0];"
        " data=m.fetch(n, '(RFC822)')[1][0].decode();"
        " print('OK' if tok in data else 'FAIL')\""
    )

    def command_format(self, properties):
        acct = self.get_random_account()
        return (self.host, properties["mailbox"], self.secret(acct.password))

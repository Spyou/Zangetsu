"""sync/sql/017: a signed-in user cannot delete the default profile; other profiles and admin deletes still work."""
import os
import subprocess
import unittest

from test_comments_sql import Base

SQL = os.path.join(os.path.dirname(__file__), '..', 'sync', 'sql', '017_keep_default_profile.sql')


class DefaultProfileGuardTest(Base):
    @classmethod
    def setUpClass(cls):
        # the test database is a cut-down copy of the sync schema: give the trigger function a home, then load the real file
        Base.psql(cls, 'create schema if not exists sync_private')
        r = subprocess.run(['psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-d', os.environ['COMMENTS_TEST_DB'], '-f', SQL], capture_output=True, text=True)
        assert r.returncode == 0, r.stderr

    def count(self, key, pid):
        return int(self.admin_out("select count(*) from sync_api.viewer_profiles where user_key = '%s' and profile_id = '%s'" % (key, pid)))

    def admin_out(self, sql):
        return self.psql(sql).stdout.strip()

    def test_user_cannot_delete_default_but_can_delete_another(self):
        a = self.user('ren')
        self.admin("insert into sync_api.viewer_profiles (user_key, profile_id, name, is_kids) values ('%s', 'p2', 'Two', false)" % a)
        err = self.call(a, "delete from sync_api.viewer_profiles where user_key = '%s' and profile_id = 'default'" % a, ok=False)
        self.assertIn('default profile cannot be deleted', err)
        self.assertEqual(self.count(a, 'default'), 1)
        self.call(a, "delete from sync_api.viewer_profiles where user_key = '%s' and profile_id = 'p2'" % a)
        self.assertEqual(self.count(a, 'p2'), 0)

    def test_admin_cleanup_can_still_delete_default(self):
        a = self.user('kai')
        self.admin("delete from sync_api.viewer_profiles where user_key = '%s'" % a)
        self.assertEqual(self.count(a, 'default'), 0)


if __name__ == '__main__':
    unittest.main()

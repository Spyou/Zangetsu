"""Staff directory and account moderation, with SQL 001–009 and 017 applied."""
import unittest

from test_comments_sql import Base, DB


@unittest.skipUnless(DB.startswith('comments_test_'), 'isolated PostgreSQL database not configured')
class CommentsAdminStaffTest(Base):
    def test_admin_sees_mods_and_admins_but_not_plain_users(self):
        admin, mod, plain = self.user(role='admin'), self.user(role='mod'), self.user()
        rows = self.call(admin, 'select sync_api.comments_admin_staff()')
        refs = {r['account_ref']: r for r in rows}
        self.assertEqual(refs[mod]['role'], 'mod')
        self.assertEqual(refs[admin]['role'], 'admin')
        self.assertNotIn(plain, refs)
        self.assertEqual(refs[mod]['username'], self.names[mod])

    def test_a_removed_mod_drops_off_the_list(self):
        admin, mod = self.user(role='admin'), self.user(role='mod')
        self.call(admin, "select sync_api.comments_admin_set_role('%s', 'user')" % mod)
        refs = {r['account_ref'] for r in self.call(admin, 'select sync_api.comments_admin_staff()')}
        self.assertNotIn(mod, refs)

    def test_mod_can_read_staff_and_search_but_cannot_change_roles(self):
        admin, mod, member = self.user(role='admin'), self.user(role='mod'), self.user()
        refs = {r['account_ref'] for r in self.call(mod, 'select sync_api.comments_admin_staff()')}
        self.assertTrue({admin, mod}.issubset(refs))
        self.assertNotIn(member, refs)
        rows = self.call(mod, "select sync_api.comments_mod_find('%s')" % self.names[member])
        self.assertEqual(rows, [{
            'account_ref': member, 'username': self.names[member], 'role': 'user', 'banned': False,
        }])
        self.assertIn('NOT_ALLOWED', self.call(
            mod, "select sync_api.comments_admin_set_role('%s', 'mod')" % member, ok=False))

    def test_search_finds_part_of_a_name_and_uses_the_trigram_index(self):
        mod, member = self.user(role='mod'), self.user()
        part = self.names[member][2:6].lower()
        rows = self.call(mod, "select sync_api.comments_mod_find('%s')" % part)
        self.assertIn(member, {r['account_ref'] for r in rows})
        self.assertEqual(self.call(mod, "select count(*)::int from pg_indexes where indexname = 'usernames_search_trgm'"), 1)

    def test_mod_can_ban_and_unban_a_member_from_search(self):
        mod, member = self.user(role='mod'), self.user()
        self.call(mod, "select sync_api.comments_mod_set_member_ban('%s', true, 7)" % member)
        self.assertTrue(self.call(mod, "select sync_api.comments_mod_find('%s')" % self.names[member])[0]['banned'])
        self.call(mod, "select sync_api.comments_mod_set_member_ban('%s', false)" % member)
        self.assertFalse(self.call(mod, "select sync_api.comments_mod_find('%s')" % self.names[member])[0]['banned'])

    def test_directory_refuses_non_staff_and_protects_staff_targets(self):
        admin, mod, member = self.user(role='admin'), self.user(role='mod'), self.user()
        for sql in (
            'select sync_api.comments_admin_staff()',
            "select sync_api.comments_mod_find('ren')",
            "select sync_api.comments_mod_set_member_ban('%s', true)" % mod,
        ):
            self.assertIn('NOT_ALLOWED', self.call(member, sql, ok=False))
        for caller, target in ((mod, admin), (admin, mod), (mod, mod)):
            sql = "select sync_api.comments_mod_set_member_ban('%s', true)" % target
            self.assertIn('NOT_ALLOWED', self.call(caller, sql, ok=False))


if __name__ == '__main__':
    unittest.main()

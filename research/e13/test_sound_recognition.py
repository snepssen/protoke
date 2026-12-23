import unittest
from collections import Counter
import numpy as np
from sound_decode import reconstruct, ctc
from sound_score import assign, edges, lcs
from sound_learn import link, anchor, edge_data
from sound_followup import axes, reserve, extension
from sound_inputs import W, read, ORIGINAL


class Recognition(unittest.TestCase):
    def test_duplicates_and_overlaps(self):
        self.assertEqual(len(assign([10,14],[11,12],5)),2)
        self.assertEqual(len(assign([10],[11,12],5)),1)
        self.assertFalse(assign([[5,100]],[[5,140]],30))
        units = list(link([[10,70,200],[80,140]],1000))
        self.assertEqual([u['end'] for u in units],[80,140,None])
        self.assertEqual(reserve([[10],[]],[[20,50],[60]],1000),[[10,50],[60]])

    def test_unknown_areas(self):
        e = [dict(start=100,end=200,uncertain=False),dict(start=600,end=800,uncertain=True)]
        result, matches = edges(e,[102,150,401,600],1000,'start',30)
        self.assertEqual(result[:3],(1,4,2))
        self.assertEqual(matches,{0:0})
        ix,_ = edge_data(dict(t=np.arange(1000),sr=1000,frames=1000),e)
        self.assertLessEqual(max(ix),212)
        self.assertGreaterEqual(min(ix),88)
        self.assertEqual(anchor('ss'),'noise')
        self.assertEqual(anchor('something/else'),'open')

    def test_pitch_can_coexist_with_interruption(self):
        a = axes(dict(kind='renewal',semitones=3,dipDb=20))
        self.assertTrue(a['pitchChange'] and a['interruption'])
        self.assertIsNone(axes(dict(kind='unknown'))['pitchChange'])

    def test_repeated_characters_and_skips(self):
        ids = [1,1,0,1,2,1,2]
        self.assertEqual([t['word'] for t in ctc(np.eye(3)[ids],['','a','|'])],['aa','a'])
        rows = [dict(start=100*i,end=100*i+50,word=w) for i,w in enumerate('i go go away now'.split())]
        p = reconstruct(rows,[],1000,'i go away from now'.split())
        self.assertEqual([w['reconstruction'] for w in p['words']],'i go go away now'.split())
        self.assertTrue(p['words'][2]['possibleRepeat'])
        self.assertEqual(lcs(['go','go'],['go']),1)
        fused = dict(word='abxyz',position=0,reconstruction='abxyz',possibleFragment=False,
                     possibleRepeat=False,occurrenceIds=[1])
        self.assertEqual(extension(fused,['ab','xyz']),['abxyz'])
        self.assertEqual(extension(dict(fused,occurrenceIds=[1,2]),['ab','xyz']),['ab','xyz'])

    @unittest.skipUnless((W/'candidate-layer.json').exists(),'private benchmark')
    def test_private_artifacts(self):
        c = read(W/'candidate-layer.json')
        ref = read(W/'reference-layer.json')
        self.assertEqual(len(c),63)
        self.assertEqual(set(Counter(r['song'] for r in ref.values()).values()),{9})
        self.assertEqual(sum(len(r['events']) for r in ref.values()),563)
        for t in read(ORIGINAL/'master.json'):
            k = t['clip']
            for a,b in zip(t['events'],ref[k]['events'],strict=True):
                self.assertEqual(a,{key:b[key] for key in a})
            r = c[k]
            units = r['occurrences']
            self.assertEqual(len(units),len({u['occurrence'] for u in units}))
            self.assertTrue(all(u['end'] is None or u['end']>u['start'] for u in units))
            ids = [i for w in r['passage']['words'] for i in w['occurrenceIds']]
            self.assertEqual(len(ids),len(set(ids)))
            self.assertTrue(set(ids)<={u['id'] for u in units})
            self.assertEqual(r['outside'],'unknown')


if __name__=='__main__':
    unittest.main()

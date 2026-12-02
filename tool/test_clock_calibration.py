import unittest
from check_clock_calibration import calibrate

class CalibrationTests(unittest.TestCase):
    def pairs(self):
        return [dict(device_us=i*30000000, reference_us=1700000000000000+i*30000000*1.0001,
                     uncertainty_us=100, split='fit' if i<3 else 'validation') for i in range(5)]
    def test_offset_and_drift(self):
        result=calibrate(self.pairs())
        self.assertAlmostEqual(result['drift_ppm'],100,places=4)
        self.assertTrue(result['meets_supplied_error_budget'])
    def test_validation_disagreement(self):
        rows=self.pairs();rows[-1]['reference_us']+=100000
        self.assertFalse(calibrate(rows)['meets_supplied_error_budget'])
    def test_reference_uncertainty_is_not_ignored(self):
        rows=self.pairs();rows[-1]['uncertainty_us']=30000
        self.assertFalse(calibrate(rows)['meets_supplied_error_budget'])
    def test_reboot_rejected(self):
        rows=self.pairs();rows[-1]['device_us']=0
        with self.assertRaises(ValueError):calibrate(rows)
    def test_short_interval_rejected(self):
        rows=self.pairs()
        for row in rows: row['device_us']/=100
        with self.assertRaises(ValueError):calibrate(rows)
    def test_nan_rejected(self):
        rows=self.pairs();rows[0]['device_us']=float('nan')
        with self.assertRaises(ValueError):calibrate(rows)

if __name__=='__main__': unittest.main()

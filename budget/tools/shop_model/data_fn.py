import re
def norm(s): return re.sub('[^a-z]+',' ',re.sub("['’`]",'',s.lower())).strip()
